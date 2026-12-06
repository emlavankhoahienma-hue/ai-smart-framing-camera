import SwiftUI

// MARK: - Unified 47-Icon Precision Optical Vector System (24x24 Grid, 1.65pt Uniform Stroke)
// Every icon across the Photo Darkroom & Toolbar shares the exact same optical box (3.5...20.5),
// stroke weight, round caps/joins, and legibility tuning at 16pt–22pt @3x Retina.

public enum StudioOpticalIcon: String, CaseIterable, Identifiable, Sendable {
    // 1. Header & Primary Actions (#01–#10)
    case close              // #01 Đóng
    case info               // #02 Thông số & RGB
    case save               // #03 Lưu vào Ảnh
    case share              // #04 Chia sẻ
    case more               // #05 Tùy chọn thêm
    case undo               // #06 Hoàn tác
    case redo               // #07 Làm lại
    case splitCompare       // #08 So sánh gốc
    case liveText           // #09 Chép chữ OCR
    case reset              // #10 Đặt lại gốc

    // 2. Main Navigation & Catalog (#11–#16)
    case tabLook            // #11 Tab Màu phim (35mm Filmstrip)
    case tabAdjust          // #12 Tab Chỉnh ảnh (Sliders)
    case tabEffects         // #13 Tab Hiệu ứng (Dual Optical Filter Rings)
    case tabAIEdit          // Tab Sửa AI (Monoline Precision Retouch Brush)
    case tabCrop            // #14 Tab Cắt & Xoay
    case catalogGrid        // #15 Danh mục tất cả
    case favoriteHeart      // #16 Yêu thích

    // 3. 16 Adjustment Tools (#17–#32)
    case brilliance         // Độ chói (Apple Photos Brilliance)
    case exposure           // #17 Phơi sáng EV
    case brightness         // Độ sáng (Midtone Brightness)
    case blackPoint         // Điểm đen (Black Point)
    case whites             // Điểm trắng (Whites)
    case contrast           // #18 Tương phản
    case highlights         // #19 Vùng sáng
    case shadows            // #20 Vùng tối
    case warmth             // #21 Độ ấm WB
    case tint               // #22 Sắc độ Tint (Pipette Eyedropper)
    case saturation         // #23 Bão hòa (Half-filled Droplet)
    case vibrance           // #24 Rực rỡ (Faceted Optical Crystal)
    case hsl                // #25 Màu HSL (6-Spoke Color Wheel)
    case curves             // #26 Đường cong S-Curve
    case detail             // #27 Độ nét & Clarity (Sharp Prism Triangle)
    case noiseReduction     // Khử nhiễu (Denoise Wave Grid)

    // 4. 14 Optical & Analog Effects (#28–#41)
    case grain              // #28 Hạt phim (Halide Stipple Matrix)
    case halation           // #29 Quầng đỏ (Concentric Glowing Light Halo)
    case bloom              // #30 Tỏa sáng (Soft Diffused Radial Glow)
    case vignette           // #31 Tối góc (Shaded Corners + Open Oval)
    case dust               // #32 Bụi phim (Concentric Lens Speckles)
    case flare              // #33 Lóa nắng (Hexagonal 6-Blade Aperture)
    case leak               // #34 Lọt sáng (Diagonal Film Light Rays)
    case burn               // #35 Cháy mép (Organic Flame)
    case expired            // #36 Phim hết hạn (Hourglass)
    case fade               // #37 Phai mờ (3-Step Lifted-Black Matte Bars)
    case prism              // #38 Lăng kính (Refractive Triangle in Ring)
    case star               // #39 Sao sáng (4-Point Cross-Screen Filter)
    case date               // #40 Ngày giờ (Retro Date Frame)
    case frame              // #41 Khung ảnh (Archival Polaroid/Leica Frame)

    // 5. Crop Sub-Tools, AI Balance & Confirm (#42–#47)
    case aspectRatio        // #42 Tỷ lệ khung
    case straighten         // #43 Cân thẳng góc
    case rotate90           // #44 Xoay 90°
    case flipHorizontal     // #45 Lật ngang
    case aiBalance          // #46 AI Cân màu (Equilibrium Balance Scale)
    case confirmCheck       // #47 Xác nhận

    // Auxiliary Micro-Icons (Unified Same Stroke Grid)
    case backChevron        // < Quay lại trong In-Place Deck
    case shuffle            // Đổi ngẫu nhiên mẫu (Leak/Dust)
    case plusNew            // + Tạo công thức mới

    public var id: String { rawValue }
}

public struct StudioOpticalIconView: View {
    public let icon: StudioOpticalIcon
    public let size: CGFloat
    public let color: Color
    public let strokeScale: CGFloat

    public init(
        _ icon: StudioOpticalIcon,
        size: CGFloat = 20,
        color: Color = AlignTheme.studioInkPrimary,
        strokeScale: CGFloat = 1.0
    ) {
        self.icon = icon
        self.size = size
        self.color = color
        self.strokeScale = strokeScale
    }

    public var body: some View {
        Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: false) { ctx, canvasSize in
            let s = min(canvasSize.width, canvasSize.height) / 24.0
            let ox = (canvasSize.width - 24.0 * s) * 0.5
            let oy = (canvasSize.height - 24.0 * s) * 0.5
            let baseLineWidth = max(1.15, 1.65 * s * strokeScale)
            let style = StrokeStyle(lineWidth: baseLineWidth, lineCap: .round, lineJoin: .round)
            let thinStyle = StrokeStyle(lineWidth: max(0.95, 1.30 * s * strokeScale), lineCap: .round, lineJoin: .round)

            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: ox + x * s, y: oy + y * s)
            }
            func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
                CGRect(x: ox + x * s, y: oy + y * s, width: w * s, height: h * s)
            }
            func stroke(_ path: Path, opacity: Double = 1.0, thin: Bool = false) {
                ctx.stroke(path, with: .color(color.opacity(opacity)), style: thin ? thinStyle : style)
            }
            func fill(_ path: Path, opacity: Double = 1.0) {
                ctx.fill(path, with: .color(color.opacity(opacity)))
            }
            func circle(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) -> Path {
                Path(ellipseIn: rect(cx - r, cy - r, r * 2, r * 2))
            }
            func roundRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> Path {
                Path(roundedRect: rect(x, y, w, h), cornerRadius: r * s)
            }
            func line(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) -> Path {
                var p = Path()
                p.move(to: pt(x1, y1))
                p.addLine(to: pt(x2, y2))
                return p
            }

            switch icon {
            // 1. Header & Primary Actions
            case .close:
                var p = Path()
                p.move(to: pt(6, 6)); p.addLine(to: pt(18, 18))
                p.move(to: pt(18, 6)); p.addLine(to: pt(6, 18))
                stroke(p)

            case .info:
                stroke(circle(12, 12, 8.6))
                stroke(line(12, 11.2, 12, 16.0))
                fill(circle(12, 8.0, 0.95))

            case .save:
                var p = Path()
                p.move(to: pt(12, 4.2)); p.addLine(to: pt(12, 14.8))
                p.move(to: pt(8.2, 11.2)); p.addLine(to: pt(12, 15.0)); p.addLine(to: pt(15.8, 11.2))
                p.move(to: pt(5.0, 19.2)); p.addLine(to: pt(19.0, 19.2))
                stroke(p)

            case .share:
                var p = Path()
                p.move(to: pt(12, 13.8)); p.addLine(to: pt(12, 4.2))
                p.move(to: pt(8.6, 7.6)); p.addLine(to: pt(12, 4.2)); p.addLine(to: pt(15.4, 7.6))
                p.move(to: pt(7.5, 10.5)); p.addLine(to: pt(5.8, 10.5))
                p.addArc(tangent1End: pt(4.2, 10.5), tangent2End: pt(4.2, 12.2), radius: 1.6 * s)
                p.addLine(to: pt(4.2, 18.2))
                p.addArc(tangent1End: pt(4.2, 19.8), tangent2End: pt(5.8, 19.8), radius: 1.6 * s)
                p.addLine(to: pt(18.2, 19.8))
                p.addArc(tangent1End: pt(19.8, 19.8), tangent2End: pt(19.8, 18.2), radius: 1.6 * s)
                p.addLine(to: pt(19.8, 12.2))
                p.addArc(tangent1End: pt(19.8, 10.5), tangent2End: pt(18.2, 10.5), radius: 1.6 * s)
                p.addLine(to: pt(16.5, 10.5))
                stroke(p)

            case .more:
                fill(circle(6.2, 12, 1.45))
                fill(circle(12.0, 12, 1.45))
                fill(circle(17.8, 12, 1.45))

            case .undo:
                var p = Path()
                p.move(to: pt(9.8, 6.4)); p.addLine(to: pt(5.4, 10.6)); p.addLine(to: pt(9.8, 14.8))
                p.move(to: pt(6.0, 10.6)); p.addLine(to: pt(13.8, 10.6))
                p.addArc(center: pt(13.8, 14.6), radius: 4.0 * s, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
                p.addLine(to: pt(11.6, 18.6))
                stroke(p)

            case .redo:
                var p = Path()
                p.move(to: pt(14.2, 6.4)); p.addLine(to: pt(18.6, 10.6)); p.addLine(to: pt(14.2, 14.8))
                p.move(to: pt(18.0, 10.6)); p.addLine(to: pt(10.2, 10.6))
                p.addArc(center: pt(10.2, 14.6), radius: 4.0 * s, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: true)
                p.addLine(to: pt(12.4, 18.6))
                stroke(p)

            case .splitCompare:
                // Clean Apple-grade before/after split frame
                stroke(roundRect(3.8, 5.2, 16.4, 13.6, 2.4))
                stroke(line(12.0, 4.0, 12.0, 20.0))
                fill(roundRect(5.2, 6.6, 5.4, 10.8, 1.0), opacity: 0.34)

            case .liveText:
                // Corner brackets + 3 crisp horizontal text lines (clearly distinct from Vignette!)
                var b = Path()
                b.move(to: pt(4.2, 8.2)); b.addLine(to: pt(4.2, 5.6)); b.addQuadCurve(to: pt(5.6, 4.2), control: pt(4.2, 4.2)); b.addLine(to: pt(8.2, 4.2))
                b.move(to: pt(15.8, 4.2)); b.addLine(to: pt(18.4, 4.2)); b.addQuadCurve(to: pt(19.8, 5.6), control: pt(19.8, 4.2)); b.addLine(to: pt(19.8, 8.2))
                b.move(to: pt(19.8, 15.8)); b.addLine(to: pt(19.8, 18.4)); b.addQuadCurve(to: pt(18.4, 19.8), control: pt(19.8, 19.8)); b.addLine(to: pt(15.8, 19.8))
                b.move(to: pt(8.2, 19.8)); b.addLine(to: pt(5.6, 19.8)); b.addQuadCurve(to: pt(4.2, 18.4), control: pt(4.2, 19.8)); b.addLine(to: pt(4.2, 15.8))
                stroke(b)
                var t = Path()
                t.move(to: pt(7.8, 9.0)); t.addLine(to: pt(16.2, 9.0))
                t.move(to: pt(7.8, 12.2)); t.addLine(to: pt(16.2, 12.2))
                t.move(to: pt(7.8, 15.4)); t.addLine(to: pt(13.2, 15.4))
                stroke(t)

            case .reset:
                var p = Path()
                p.addArc(center: pt(12, 12), radius: 7.4 * s, startAngle: .degrees(-145), endAngle: .degrees(165), clockwise: false)
                stroke(p)
                var a = Path()
                a.move(to: pt(5.2, 4.8)); a.addLine(to: pt(5.6, 8.6)); a.addLine(to: pt(9.4, 8.2))
                stroke(a)

            // 2. Main Navigation & Catalog (Apple Photos Native High-Contrast Iconography)
            case .tabLook:
                // Iconic triple overlapping Venn rings (Apple Photos Filters / Bộ lọc)
                stroke(circle(12.0, 8.8, 4.9), opacity: 0.96)
                stroke(circle(8.9, 14.2, 4.9), opacity: 0.78)
                stroke(circle(15.1, 14.2, 4.9), opacity: 0.78)

            case .tabAdjust:
                // Iconic Apple Photos Adjust dial (bold luminous center disc + orbiting precision dots)
                fill(circle(12.0, 12.0, 5.0))
                for i in 0..<8 {
                    let a = CGFloat(i) * .pi / 4.0 - .pi / 2.0
                    let rDot: CGFloat = (i == 0 || i == 4) ? 1.15 : 0.95
                    fill(circle(12.0 + cos(a) * 8.6, 12.0 + sin(a) * 8.6, rDot), opacity: 0.92)
                }

            case .tabEffects:
                // Dual optical diffusion / filter rings with luminous center sparkle
                stroke(circle(9.5, 12.0, 5.4))
                stroke(circle(14.5, 12.0, 5.4), opacity: 0.72)
                fill(circle(12.0, 12.0, 1.65))

            case .tabAIEdit:
                // Clean Apple-Photos-style monoline retouch brush (slanted handle + soft teardrop tip, zero cliché sparkles)
                var handle = Path()
                handle.move(to: pt(19.2, 4.8))
                handle.addLine(to: pt(11.6, 12.4))
                handle.move(to: pt(16.6, 4.6))
                handle.addLine(to: pt(19.4, 7.4))
                handle.addLine(to: pt(12.6, 14.2))
                handle.addLine(to: pt(9.8, 11.4))
                handle.closeSubpath()
                stroke(handle)
                var tip = Path()
                tip.move(to: pt(9.8, 11.8))
                tip.addCurve(to: pt(4.6, 19.2), control1: pt(6.6, 12.6), control2: pt(5.8, 16.4))
                tip.addCurve(to: pt(12.2, 14.2), control1: pt(8.4, 19.6), control2: pt(11.6, 17.4))
                tip.closeSubpath()
                fill(tip, opacity: 0.28)
                stroke(tip)

            case .tabCrop:
                // Iconic Apple Photos crop brackets + subtle rotate arc arrows
                var p = Path()
                p.move(to: pt(7.6, 4.2)); p.addLine(to: pt(7.6, 16.4)); p.addLine(to: pt(19.8, 16.4))
                p.move(to: pt(4.2, 7.6)); p.addLine(to: pt(16.4, 7.6)); p.addLine(to: pt(16.4, 19.8))
                stroke(p)
                // Top-right micro rotation arc arrow
                var trArc = Path()
                trArc.addArc(center: pt(16.6, 7.4), radius: 3.4 * s, startAngle: .degrees(-85), endAngle: .degrees(-10), clockwise: false)
                stroke(trArc, opacity: 0.78, thin: true)
                // Bottom-left micro rotation arc arrow
                var blArc = Path()
                blArc.addArc(center: pt(7.4, 16.6), radius: 3.4 * s, startAngle: .degrees(95), endAngle: .degrees(170), clockwise: false)
                stroke(blArc, opacity: 0.78, thin: true)

            case .catalogGrid:
                stroke(roundRect(4.4, 4.4, 6.2, 6.2, 1.4))
                stroke(roundRect(13.4, 4.4, 6.2, 6.2, 1.4))
                stroke(roundRect(4.4, 13.4, 6.2, 6.2, 1.4))
                stroke(roundRect(13.4, 13.4, 6.2, 6.2, 1.4))

            case .favoriteHeart:
                var p = Path()
                p.move(to: pt(12, 19.4))
                p.addCurve(to: pt(4.4, 10.2), control1: pt(7.8, 16.4), control2: pt(4.4, 13.4))
                p.addArc(center: pt(8.2, 8.6), radius: 3.8 * s, startAngle: .degrees(160), endAngle: .degrees(-15), clockwise: false)
                p.addArc(center: pt(15.8, 8.6), radius: 3.8 * s, startAngle: .degrees(195), endAngle: .degrees(20), clockwise: false)
                p.addCurve(to: pt(12, 19.4), control1: pt(19.6, 13.4), control2: pt(16.2, 16.4))
                p.closeSubpath()
                stroke(p)

            // 3. 16 Adjustment Tools (High-Contrast Apple Photos Filled/Half-Shaded Silhouettes)
            case .brilliance:
                // Iconic Apple Photos Brilliance: crisp circular ring + bold yin-yang radiant balance sweep
                stroke(circle(12.0, 12.0, 8.2))
                var yy = Path()
                yy.addArc(center: pt(12.0, 12.0), radius: 8.1 * s, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
                yy.addArc(center: pt(12.0, 16.05), radius: 4.05 * s, startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false)
                yy.addArc(center: pt(12.0, 7.95), radius: 4.05 * s, startAngle: .degrees(90), endAngle: .degrees(270), clockwise: true)
                yy.closeSubpath()
                fill(yy)
                fill(circle(12.0, 16.05, 1.55))

            case .exposure:
                // Iconic Apple Photos Exposure: crisp circular badge with clean stacked '+' and '-'
                stroke(circle(12.0, 12.0, 8.4))
                var plusMinus = Path()
                // Top '+'
                plusMinus.move(to: pt(9.2, 9.0)); plusMinus.addLine(to: pt(14.8, 9.0))
                plusMinus.move(to: pt(12.0, 6.2)); plusMinus.addLine(to: pt(12.0, 11.8))
                // Bottom '-'
                plusMinus.move(to: pt(9.2, 15.6)); plusMinus.addLine(to: pt(14.8, 15.6))
                stroke(plusMinus)

            case .brightness:
                // High-contrast Apple Photos Brightness: bold solid sun core + 8 crisp rays
                fill(circle(12.0, 12.0, 4.1))
                for deg in stride(from: 0.0, to: 360.0, by: 45.0) {
                    let rad = CGFloat(deg) * .pi / 180.0
                    stroke(line(12.0 + cos(rad) * 6.3, 12.0 + sin(rad) * 6.3,
                                12.0 + cos(rad) * 8.9, 12.0 + sin(rad) * 8.9))
                }

            case .blackPoint:
                // Iconic Apple Photos Black Point: crisp outer ring + bold lower-right shadow fill + inner crescent
                stroke(circle(12.0, 12.0, 8.2))
                fill(circle(12.0, 12.0, 4.4))
                var lowerArc = Path()
                lowerArc.addArc(center: pt(12.0, 12.0), radius: 8.1 * s, startAngle: .degrees(15), endAngle: .degrees(165), clockwise: false)
                lowerArc.closeSubpath()
                fill(lowerArc, opacity: 0.86)

            case .whites:
                // High-contrast Whites: crisp outer ring + bright upper specular dome
                stroke(circle(12.0, 12.0, 8.2))
                var upper = Path()
                upper.addArc(center: pt(12.0, 12.0), radius: 8.1 * s, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
                upper.closeSubpath()
                fill(upper)

            case .noiseReduction:
                // Apple Photos Noise Reduction: crisp stipple grain matrix transitioning to clean signal
                let topDots: [(CGFloat, CGFloat, CGFloat)] = [
                    (6.0, 6.2, 1.15), (10.0, 5.4, 1.05), (14.2, 6.4, 1.15), (18.0, 5.6, 1.05),
                    (7.8, 9.6, 1.10), (12.0, 9.2, 1.10), (16.2, 9.8, 1.05)
                ]
                for (x, y, r) in topDots {
                    fill(circle(x, y, r), opacity: 0.88)
                }
                stroke(line(4.6, 14.0, 19.4, 14.0))
                stroke(line(6.2, 17.8, 17.8, 17.8), opacity: 0.72)

            case .contrast:
                // Iconic Apple Photos Contrast: crisp bold half-filled circle
                stroke(circle(12.0, 12.0, 8.3))
                var half = Path()
                half.addArc(center: pt(12.0, 12.0), radius: 8.2 * s, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
                half.closeSubpath()
                fill(half)

            case .highlights:
                // Iconic Apple Photos Highlights (left horizontal luminous hatching + right solid white half!)
                stroke(circle(12.0, 12.0, 8.3))
                var rightHalf = Path()
                rightHalf.addArc(center: pt(12.0, 12.0), radius: 8.2 * s, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
                rightHalf.closeSubpath()
                fill(rightHalf)
                // Left-side crisp horizontal hatch bars clipped inside circle geometry
                let hatchYs: [(CGFloat, CGFloat)] = [
                    (6.6, 6.2), (8.8, 4.6), (11.0, 4.0), (13.2, 4.0), (15.4, 4.8), (17.4, 6.4)
                ]
                for (hy, lx) in hatchYs {
                    stroke(line(lx, hy, 12.0, hy), opacity: 0.88, thin: true)
                }

            case .shadows:
                // Iconic Apple Photos Shadows (symmetric twin of Highlights: left open ring + right horizontal shadow hatching!)
                stroke(circle(12.0, 12.0, 8.3))
                stroke(line(12.0, 3.8, 12.0, 20.2), thin: true)
                let hatchYs: [(CGFloat, CGFloat)] = [
                    (6.6, 17.8), (8.8, 19.4), (11.0, 20.0), (13.2, 20.0), (15.4, 19.2), (17.4, 17.6)
                ]
                for (hy, rx) in hatchYs {
                    stroke(line(12.0, hy, rx, hy), opacity: 0.88, thin: true)
                }

            case .warmth:
                // High-contrast Apple Photos Warmth thermometer with bold bulb + scale ticks
                var p = Path()
                p.move(to: pt(9.8, 13.4)); p.addLine(to: pt(9.8, 5.8))
                p.addArc(center: pt(11.6, 5.8), radius: 1.8 * s, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
                p.addLine(to: pt(13.4, 13.4))
                p.addArc(center: pt(11.6, 16.4), radius: 3.4 * s, startAngle: .degrees(-55), endAngle: .degrees(235), clockwise: false)
                p.closeSubpath()
                stroke(p)
                fill(circle(11.6, 16.4, 2.0))
                stroke(line(11.6, 9.6, 11.6, 15.0))
                stroke(line(15.6, 7.6, 17.6, 7.6), opacity: 0.78, thin: true)
                stroke(line(15.6, 10.6, 17.2, 10.6), opacity: 0.78, thin: true)

            case .tint:
                // Clean bold optical tint droplet (matches Apple Photos Tint / Color Cast clarity)
                var drop = Path()
                drop.move(to: pt(12.0, 3.8))
                drop.addCurve(to: pt(6.2, 14.2), control1: pt(9.0, 8.0), control2: pt(6.2, 10.8))
                drop.addArc(center: pt(12.0, 14.2), radius: 5.8 * s, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: true)
                drop.addCurve(to: pt(12.0, 3.8), control1: pt(17.8, 10.8), control2: pt(15.0, 8.0))
                drop.closeSubpath()
                stroke(drop)
                var innerArc = Path()
                innerArc.addArc(center: pt(12.0, 14.2), radius: 3.2 * s, startAngle: .degrees(105), endAngle: .degrees(172), clockwise: false)
                stroke(innerArc, opacity: 0.85, thin: true)

            case .saturation:
                // Iconic Apple Photos Saturation: crisp concentric half-solid color density orb
                stroke(circle(12.0, 12.0, 8.3))
                fill(circle(12.0, 12.0, 4.4))
                var outerArc = Path()
                outerArc.addArc(center: pt(12.0, 12.0), radius: 6.4 * s, startAngle: .degrees(-65), endAngle: .degrees(65), clockwise: false)
                stroke(outerArc, opacity: 0.82, thin: true)

            case .vibrance:
                // High-contrast layered optical diamond / prism gem
                var gem = Path()
                gem.move(to: pt(7.2, 5.4)); gem.addLine(to: pt(16.8, 5.4)); gem.addLine(to: pt(20.0, 10.2))
                gem.addLine(to: pt(12.0, 19.4)); gem.addLine(to: pt(4.0, 10.2)); gem.closeSubpath()
                stroke(gem)
                var rightFacet = Path()
                rightFacet.move(to: pt(12.0, 5.4)); rightFacet.addLine(to: pt(16.8, 5.4))
                rightFacet.addLine(to: pt(20.0, 10.2)); rightFacet.addLine(to: pt(12.0, 19.4))
                rightFacet.closeSubpath()
                fill(rightFacet, opacity: 0.34)
                stroke(line(4.4, 10.2, 19.6, 10.2), opacity: 0.72, thin: true)

            case .hsl:
                // #25 Precision 6-Spoke Color Wheel (100% distinct from Filmstrip #11!)
                stroke(circle(12, 12, 8.4))
                stroke(circle(12, 12, 3.0))
                var spokes = Path()
                for i in 0..<6 {
                    let a = CGFloat(i) * .pi / 3.0
                    spokes.move(to: pt(12 + cos(a) * 3.0, 12 + sin(a) * 3.0))
                    spokes.addLine(to: pt(12 + cos(a) * 8.4, 12 + sin(a) * 8.4))
                }
                stroke(spokes, thin: true)

            case .curves:
                stroke(roundRect(4.2, 4.2, 15.6, 15.6, 2.2), opacity: 0.45, thin: true)
                var sCurve = Path()
                sCurve.move(to: pt(5.4, 18.6))
                sCurve.addCurve(to: pt(18.6, 5.4), control1: pt(10.8, 18.4), control2: pt(13.2, 5.6))
                stroke(sCurve)
                fill(circle(9.2, 15.2, 1.5))
                fill(circle(14.8, 8.8, 1.5))

            case .detail:
                // Iconic Apple Photos Sharpness / Definition triangle (left crisp edge, right solid facet)
                var tri = Path()
                tri.move(to: pt(12.0, 4.2)); tri.addLine(to: pt(4.2, 18.8)); tri.addLine(to: pt(19.8, 18.8)); tri.closeSubpath()
                stroke(tri)
                var rightTri = Path()
                rightTri.move(to: pt(12.0, 4.4)); rightTri.addLine(to: pt(12.0, 18.8)); rightTri.addLine(to: pt(19.6, 18.8)); rightTri.closeSubpath()
                fill(rightTri, opacity: 0.85)

            // 4. 14 Optical & Analog Effects
            case .grain:
                let coords: [(CGFloat, CGFloat)] = [
                    (12, 5.2), (8.4, 7.2), (15.6, 7.2),
                    (6.2, 11.0), (10.0, 11.0), (14.0, 11.0), (17.8, 11.0),
                    (8.4, 14.8), (12.0, 14.8), (15.6, 14.8),
                    (10.0, 18.4), (14.0, 18.4), (12.0, 9.0), (12.0, 12.8)
                ]
                for (gx, gy) in coords {
                    fill(circle(gx, gy, 1.05))
                }

            case .halation:
                // #29 Concentric Glowing Light Halo (corrected semantics — NOT flame!)
                fill(circle(12, 12, 2.6))
                stroke(circle(12, 12, 5.6), opacity: 0.85, thin: true)
                var outer = Path()
                for i in 0..<8 {
                    let startDeg = Double(i) * 45.0 + 8.0
                    let endDeg = startDeg + 26.0
                    outer.addArc(center: pt(12, 12), radius: 8.6 * s, startAngle: .degrees(startDeg), endAngle: .degrees(endDeg), clockwise: false)
                }
                stroke(outer, opacity: 0.65, thin: true)

            case .bloom:
                // #30 Soft Diffused Radial Glow (soft core + 8 uniform mist droplets/rays)
                fill(circle(12, 12, 3.2), opacity: 0.90)
                for i in 0..<8 {
                    let a = CGFloat(i) * .pi / 4.0
                    fill(circle(12 + cos(a) * 6.8, 12 + sin(a) * 6.8, 1.15), opacity: 0.55)
                }
                stroke(circle(12, 12, 6.8), opacity: 0.25, thin: true)

            case .vignette:
                // #31 Rounded Frame with Darkened Corners + Open Bright Oval (distinct from Live Text #09!)
                stroke(roundRect(4.0, 4.6, 16.0, 14.8, 2.4))
                stroke(Path(ellipseIn: rect(6.6, 7.2, 10.8, 9.6)), opacity: 0.72, thin: true)
                // Corner shading arcs emphasizing darkened outer corners
                var corners = Path()
                corners.move(to: pt(4.2, 7.8)); corners.addLine(to: pt(7.8, 4.8))
                corners.move(to: pt(19.8, 7.8)); corners.addLine(to: pt(16.2, 4.8))
                corners.move(to: pt(4.2, 16.2)); corners.addLine(to: pt(7.8, 19.2))
                corners.move(to: pt(19.8, 16.2)); corners.addLine(to: pt(16.2, 19.2))
                stroke(corners, opacity: 0.55, thin: true)

            case .dust:
                stroke(circle(12, 12, 6.2))
                stroke(circle(12, 12, 2.8), opacity: 0.65, thin: true)
                fill(circle(6.2, 6.2, 1.0))
                fill(circle(18.2, 7.2, 0.85))
                fill(circle(17.4, 17.8, 1.0))
                fill(circle(6.8, 17.4, 0.75))

            case .flare:
                var hex = Path()
                for i in 0..<6 {
                    let a = CGFloat(i) * .pi / 3.0 - .pi / 2.0
                    let p = pt(12 + cos(a) * 8.2, 12 + sin(a) * 8.2)
                    if i == 0 { hex.move(to: p) } else { hex.addLine(to: p) }
                }
                hex.closeSubpath()
                stroke(hex)
                stroke(circle(12, 12, 3.0))
                var blades = Path()
                for i in 0..<6 {
                    let a = CGFloat(i) * .pi / 3.0 - .pi / 2.0
                    let a2 = a + 0.52
                    blades.move(to: pt(12 + cos(a) * 8.0, 12 + sin(a) * 8.0))
                    blades.addLine(to: pt(12 + cos(a2) * 3.2, 12 + sin(a2) * 3.2))
                }
                stroke(blades, opacity: 0.65, thin: true)

            case .leak:
                var p = Path()
                p.move(to: pt(4.6, 16.8)); p.addQuadCurve(to: pt(12.2, 5.2), control: pt(8.6, 14.0))
                p.move(to: pt(8.6, 19.0)); p.addQuadCurve(to: pt(16.6, 6.6), control: pt(13.0, 15.6))
                p.move(to: pt(13.0, 19.4)); p.addQuadCurve(to: pt(19.4, 10.6), control: pt(16.8, 16.6))
                stroke(p)

            case .burn:
                // #35 Organic Flame (semantically matched to "Cháy mép / Film Burn"!)
                var flame = Path()
                flame.move(to: pt(12.4, 4.0))
                flame.addCurve(to: pt(9.8, 11.4), control1: pt(13.0, 7.2), control2: pt(9.8, 8.6))
                flame.addCurve(to: pt(12.0, 13.8), control1: pt(9.8, 12.9), control2: pt(10.8, 13.8))
                flame.addCurve(to: pt(14.2, 11.3), control1: pt(13.3, 13.8), control2: pt(14.2, 12.8))
                flame.addCurve(to: pt(15.4, 9.0), control1: pt(14.2, 10.3), control2: pt(14.7, 9.6))
                flame.addCurve(to: pt(18.0, 14.4), control1: pt(17.1, 10.4), control2: pt(18.0, 12.2))
                flame.addArc(center: pt(12.0, 14.4), radius: 6.0 * s, startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
                flame.addCurve(to: pt(12.4, 4.0), control1: pt(6.0, 10.6), control2: pt(8.8, 7.6))
                flame.closeSubpath()
                stroke(flame)

            case .expired:
                var p = Path()
                p.move(to: pt(6.8, 4.4)); p.addLine(to: pt(17.2, 4.4))
                p.move(to: pt(6.8, 19.6)); p.addLine(to: pt(17.2, 19.6))
                p.move(to: pt(8.2, 4.4)); p.addLine(to: pt(8.2, 7.0))
                p.addQuadCurve(to: pt(12.0, 12.0), control: pt(8.2, 10.2))
                p.addQuadCurve(to: pt(8.2, 17.0), control: pt(8.2, 13.8))
                p.addLine(to: pt(8.2, 19.6))
                p.move(to: pt(15.8, 4.4)); p.addLine(to: pt(15.8, 7.0))
                p.addQuadCurve(to: pt(12.0, 12.0), control: pt(15.8, 10.2))
                p.addQuadCurve(to: pt(15.8, 17.0), control: pt(15.8, 13.8))
                p.addLine(to: pt(15.8, 19.6))
                stroke(p)

            case .fade:
                // #37 3-Step Lifted-Black Matte Density Stack (replaces cloud — zero iCloud/weather confusion!)
                stroke(roundRect(4.4, 4.4, 15.2, 15.2, 2.4))
                fill(roundRect(6.4, 14.8, 11.2, 2.8, 0.8), opacity: 0.92)
                fill(roundRect(6.4, 10.6, 11.2, 2.8, 0.8), opacity: 0.50)
                fill(roundRect(6.4, 6.4, 11.2, 2.8, 0.8), opacity: 0.20)

            case .prism:
                stroke(circle(12, 12, 8.4))
                var tri = Path()
                tri.move(to: pt(12, 7.2)); tri.addLine(to: pt(16.5, 15.4)); tri.addLine(to: pt(7.5, 15.4)); tri.closeSubpath()
                stroke(tri)

            case .star:
                // #39 Concave 4-Point Cross-Screen Diffraction Star + Diagonal Micro-Rays (zero '+' reticle look!)
                var star = Path()
                star.move(to: pt(12.0, 3.4))
                star.addQuadCurve(to: pt(20.6, 12.0), control: pt(13.4, 10.6))
                star.addQuadCurve(to: pt(12.0, 20.6), control: pt(13.4, 13.4))
                star.addQuadCurve(to: pt(3.4, 12.0), control: pt(10.6, 13.4))
                star.addQuadCurve(to: pt(12.0, 3.4), control: pt(10.6, 10.6))
                star.closeSubpath()
                stroke(star)
                fill(star, opacity: 0.20)
                var diag = Path()
                diag.move(to: pt(6.6, 6.6)); diag.addLine(to: pt(8.6, 8.6))
                diag.move(to: pt(17.4, 6.6)); diag.addLine(to: pt(15.4, 8.6))
                diag.move(to: pt(6.6, 17.4)); diag.addLine(to: pt(8.6, 15.4))
                diag.move(to: pt(17.4, 17.4)); diag.addLine(to: pt(15.4, 15.4))
                stroke(diag, opacity: 0.72, thin: true)

            case .date:
                stroke(roundRect(4.2, 5.6, 15.6, 13.6, 2.2))
                stroke(line(4.4, 9.8, 19.6, 9.8), thin: true)
                stroke(line(8.5, 3.8, 8.5, 6.6))
                stroke(line(15.5, 3.8, 15.5, 6.6))
                stroke(line(7.8, 14.2, 10.6, 14.2))
                stroke(line(13.4, 14.2, 16.2, 14.2))

            case .frame:
                stroke(roundRect(4.6, 3.8, 14.8, 16.4, 1.6))
                stroke(roundRect(6.8, 6.0, 10.4, 9.6, 0.6), thin: true)
                stroke(line(9.4, 18.0, 14.6, 18.0), opacity: 0.65, thin: true)

            // 5. Crop Sub-Tools, AI Balance & Confirm
            case .aspectRatio:
                stroke(roundRect(3.8, 6.0, 16.4, 12.0, 2.0))
                var inner = Path()
                inner.move(to: pt(7.2, 10.2)); inner.addLine(to: pt(7.2, 8.4)); inner.addLine(to: pt(9.2, 8.4))
                inner.move(to: pt(16.8, 13.8)); inner.addLine(to: pt(16.8, 15.6)); inner.addLine(to: pt(14.8, 15.6))
                stroke(inner, thin: true)

            case .straighten:
                var rectP = Path()
                let angle: CGFloat = -10.0 * .pi / 180.0
                let ca = cos(angle), sa = sin(angle)
                let corners: [(CGFloat, CGFloat)] = [(-7.0, -4.0), (7.0, -4.0), (7.0, 4.0), (-7.0, 4.0)]
                for (idx, c) in corners.enumerated() {
                    let rx = 12.0 + c.0 * ca - c.1 * sa
                    let ry = 10.0 + c.0 * sa + c.1 * ca
                    if idx == 0 { rectP.move(to: pt(rx, ry)) } else { rectP.addLine(to: pt(rx, ry)) }
                }
                rectP.closeSubpath()
                stroke(rectP)
                stroke(line(4.6, 18.6, 19.4, 18.6), opacity: 0.65, thin: true)
                stroke(line(12.0, 16.6, 12.0, 20.4))
                stroke(line(7.8, 17.6, 7.8, 19.6), opacity: 0.65, thin: true)
                stroke(line(16.2, 17.6, 16.2, 19.6), opacity: 0.65, thin: true)

            case .rotate90:
                var arc = Path()
                arc.addArc(center: pt(13.2, 10.4), radius: 5.8 * s, startAngle: .degrees(-85), endAngle: .degrees(5), clockwise: false)
                stroke(arc)
                var head = Path()
                head.move(to: pt(17.1, 8.6)); head.addLine(to: pt(19.0, 10.9)); head.addLine(to: pt(20.6, 8.3))
                stroke(head, thin: true)
                stroke(roundRect(4.4, 9.6, 9.8, 9.8, 1.8))

            case .flipHorizontal:
                stroke(line(12.0, 4.2, 12.0, 19.8), opacity: 0.70, thin: true)
                var leftTri = Path()
                leftTri.move(to: pt(9.4, 7.2)); leftTri.addLine(to: pt(4.4, 16.8)); leftTri.addLine(to: pt(9.4, 16.8)); leftTri.closeSubpath()
                stroke(leftTri)
                var rightTri = Path()
                rightTri.move(to: pt(14.6, 7.2)); rightTri.addLine(to: pt(19.6, 16.8)); rightTri.addLine(to: pt(14.6, 16.8)); rightTri.closeSubpath()
                fill(rightTri, opacity: 0.42)
                stroke(rightTri, opacity: 0.75)

            case .aiBalance:
                // Iconic Apple Photos Auto-Enhance Magic Wand (clean diagonal wand + 3 crisp 4-point stars!)
                var wand = Path()
                wand.move(to: pt(18.6, 18.6)); wand.addLine(to: pt(9.0, 9.0))
                stroke(wand)
                // Crisp tip collar on wand
                var tip = Path()
                tip.move(to: pt(11.4, 11.4)); tip.addLine(to: pt(9.0, 9.0))
                ctx.stroke(tip, with: .color(color), style: StrokeStyle(lineWidth: baseLineWidth * 1.6, lineCap: .round))
                // 3 crisp mini 4-point sparkles around wand tip (exact Apple Photos Auto silhouette)
                func miniStar(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) {
                    var sp = Path()
                    sp.move(to: pt(cx, cy - r))
                    sp.addQuadCurve(to: pt(cx + r, cy), control: pt(cx + r * 0.18, cy - r * 0.18))
                    sp.addQuadCurve(to: pt(cx, cy + r), control: pt(cx + r * 0.18, cy + r * 0.18))
                    sp.addQuadCurve(to: pt(cx - r, cy), control: pt(cx - r * 0.18, cy + r * 0.18))
                    sp.addQuadCurve(to: pt(cx, cy - r), control: pt(cx - r * 0.18, cy - r * 0.18))
                    sp.closeSubpath()
                    fill(sp)
                }
                miniStar(6.4, 6.6, 2.3)
                miniStar(11.8, 4.9, 1.55)
                miniStar(5.2, 12.2, 1.45)

            case .confirmCheck:
                var p = Path()
                p.move(to: pt(6.2, 12.4)); p.addLine(to: pt(10.2, 16.4)); p.addLine(to: pt(18.0, 8.2))
                stroke(p)

            // Auxiliary micro-icons
            case .backChevron:
                var p = Path()
                p.move(to: pt(14.8, 5.8)); p.addLine(to: pt(8.6, 12.0)); p.addLine(to: pt(14.8, 18.2))
                stroke(p)

            case .shuffle:
                var p = Path()
                p.move(to: pt(4.4, 7.4)); p.addLine(to: pt(8.8, 7.4)); p.addLine(to: pt(15.2, 16.6)); p.addLine(to: pt(19.6, 16.6))
                p.move(to: pt(4.4, 16.6)); p.addLine(to: pt(8.8, 16.6)); p.addLine(to: pt(15.2, 7.4)); p.addLine(to: pt(19.6, 7.4))
                p.move(to: pt(17.2, 5.2)); p.addLine(to: pt(19.6, 7.4)); p.addLine(to: pt(17.2, 9.6))
                p.move(to: pt(17.2, 14.4)); p.addLine(to: pt(19.6, 16.6)); p.addLine(to: pt(17.2, 18.8))
                stroke(p)

            case .plusNew:
                var p = Path()
                p.move(to: pt(12, 5.2)); p.addLine(to: pt(12, 18.8))
                p.move(to: pt(5.2, 12)); p.addLine(to: pt(18.8, 12))
                stroke(p)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Model -> Unified Optical Icon Mapping (Keeps Models 100% Foundation-Only)

public extension PhotoDarkroomMainTab {
    var opticalIcon: StudioOpticalIcon {
        switch self {
        case .looks: return .tabLook
        case .adjust: return .tabAdjust
        case .effects: return .tabEffects
        case .aiEdit: return .tabAIEdit
        case .crop: return .tabCrop
        }
    }
}

public extension PhotoToolKind {
    var opticalIcon: StudioOpticalIcon {
        switch self {
        case .crop: return .tabCrop
        case .brilliance: return .brilliance
        case .exposure: return .exposure
        case .brightness: return .brightness
        case .blackPoint: return .blackPoint
        case .whites: return .whites
        case .contrast: return .contrast
        case .highlights: return .highlights
        case .shadows: return .shadows
        case .warmth: return .warmth
        case .tint: return .tint
        case .saturation: return .saturation
        case .vibrance: return .vibrance
        case .hsl: return .hsl
        case .curves: return .curves
        case .detail: return .detail
        case .noiseReduction: return .noiseReduction
        }
    }
}

public extension PhotoEffectKind {
    var opticalIcon: StudioOpticalIcon {
        switch self {
        case .grain: return .grain
        case .vignette: return .vignette
        case .halation: return .halation
        case .bloom: return .bloom
        case .flare: return .flare
        case .leak: return .leak
        case .burn: return .burn
        case .expired: return .expired
        case .fade: return .fade
        case .dust: return .dust
        case .prism: return .prism
        case .star: return .star
        case .date: return .date
        case .frame: return .frame
        }
    }
}

public extension PhotoCropSubTool {
    var opticalIcon: StudioOpticalIcon {
        switch self {
        case .aspectRatio: return .aspectRatio
        case .straighten: return .straighten
        case .rotate90: return .rotate90
        case .flipHorizontal: return .flipHorizontal
        }
    }
}
