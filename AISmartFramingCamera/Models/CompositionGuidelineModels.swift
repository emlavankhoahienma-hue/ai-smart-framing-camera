//
//  CompositionGuidelineModels.swift
//  AISmartFramingCamera
//
//  Complete 31-Guideline Photographic Composition Geometry Catalog (5 Categories, Pure Vector Math).
//  Shared across Viewfinder Guidelines Overlay, Guidelines Picker Thumbnails, and AI Compose 2 Beta.
//  Zero UIKit dependencies so macOS CLI regression & 56-photo benchmark suites compile this directly.
//

import Foundation
import CoreGraphics
#if canImport(SwiftUI)
import SwiftUI
#endif

// MARK: - Guideline Category (5 Photographic Families)

public enum CompositionGuidelineCategory: String, CaseIterable, Identifiable, Sendable {
    case gridsAndLines = "Grids & Lines"
    case goldenRatio = "Golden Ratio"
    case diagonals = "Diagonals"
    case framesAndShapes = "Frames & Shapes"
    case depthAndCurves = "Depth & Curves"

    public var id: String { rawValue }

    public var displayNameVietnamese: String {
        switch self {
        case .gridsAndLines: return "Lưới & Đường căn"
        case .goldenRatio: return "Tỷ lệ vàng"
        case .diagonals: return "Đường chéo & Tam giác"
        case .framesAndShapes: return "Khung & Hình khối"
        case .depthAndCurves: return "Chiều sâu & Đường cong"
        }
    }

    public var shortTabTitle: String {
        switch self {
        case .gridsAndLines: return "Lưới & Đường"
        case .goldenRatio: return "Tỷ lệ vàng"
        case .diagonals: return "Đường chéo"
        case .framesAndShapes: return "Khung & Hình"
        case .depthAndCurves: return "Chiều sâu"
        }
    }

    public var guidelines: [CompositionGuideline] {
        CompositionGuideline.allVisibleCases.filter { $0.category == self }
    }
}

// MARK: - Asymmetric Orientation Support (4-way mirror for Spiral / Golden Triangle / L / S-Curve)

public enum CompositionGuidelineOrientation: Int, CaseIterable, Identifiable, Sendable {
    case normal = 0
    case flipHorizontal = 1
    case flipVertical = 2
    case rotate180 = 3

    public var id: Int { rawValue }

    public var next: CompositionGuidelineOrientation {
        CompositionGuidelineOrientation(rawValue: (rawValue + 1) % 4) ?? .normal
    }

    public var shortLabel: String {
        switch self {
        case .normal: return "Chuẩn"
        case .flipHorizontal: return "Lật ngang"
        case .flipVertical: return "Lật dọc"
        case .rotate180: return "Xoay 180°"
        }
    }

    /// Transforms a normalized `[0, 1] x [0, 1]` point according to this orientation.
    public func transform(_ p: CGPoint) -> CGPoint {
        switch self {
        case .normal:
            return p
        case .flipHorizontal:
            return CGPoint(x: 1.0 - p.x, y: p.y)
        case .flipVertical:
            return CGPoint(x: p.x, y: 1.0 - p.y)
        case .rotate180:
            return CGPoint(x: 1.0 - p.x, y: 1.0 - p.y)
        }
    }
}

// MARK: - 31 Photographic Composition Guidelines (+ .off)

public enum CompositionGuideline: String, CaseIterable, Identifiable, Sendable {
    case off = "off"

    // 1. Grids & Lines (11)
    case ruleOfThirds = "rule_of_thirds"
    case centerVertical = "center_vertical"
    case centerHorizontal = "center_horizontal"
    case oneThirdVertical = "one_third_vertical"
    case twoThirdsVertical = "two_thirds_vertical"
    case oneThirdHorizontal = "one_third_horizontal"
    case twoThirdsHorizontal = "two_thirds_horizontal"
    case verticalThirds = "vertical_thirds"
    case horizontalThirds = "horizontal_thirds"
    case cross = "cross"
    case grid4x4 = "grid_4x4"

    // 2. Golden Ratio (2)
    case goldenSpiral = "golden_spiral"
    case phiGrid = "phi_grid"

    // 3. Diagonals (7)
    case diagonalTopLeft = "diagonal_backslash"
    case diagonalBottomLeft = "diagonal_slash"
    case triangleV = "triangle_v"
    case xDiagonal = "x_diagonal"
    case goldenTriangle = "golden_triangle"
    case harmoniousTriangle = "harmonious_triangle"
    case baroqueDiagonal = "baroque_diagonal"

    // 4. Frames & Shapes (4)
    case circle = "circle"
    case frameInFrame = "frame_in_frame"
    case diamond = "diamond"
    case lArrangement = "l_arrangement"

    // 5. Depth & Curves (7)
    case radialCenter = "radial_center"
    case radialUpperLeft = "radial_upper_left"
    case radialUpperRight = "radial_upper_right"
    case radialLowerLeft = "radial_lower_left"
    case radialLowerRight = "radial_lower_right"
    case convergingLines = "converging_lines"
    case compoundCurve = "compound_curve"

    public var id: String { rawValue }

    public var isVisible: Bool { self != .off }

    public static let allVisibleCases: [CompositionGuideline] = Self.allCases.filter { $0 != .off }

    public var category: CompositionGuidelineCategory {
        switch self {
        case .off, .ruleOfThirds, .centerVertical, .centerHorizontal,
             .oneThirdVertical, .twoThirdsVertical, .oneThirdHorizontal, .twoThirdsHorizontal,
             .verticalThirds, .horizontalThirds, .cross, .grid4x4:
            return .gridsAndLines
        case .goldenSpiral, .phiGrid:
            return .goldenRatio
        case .diagonalTopLeft, .diagonalBottomLeft, .triangleV, .xDiagonal,
             .goldenTriangle, .harmoniousTriangle, .baroqueDiagonal:
            return .diagonals
        case .circle, .frameInFrame, .diamond, .lArrangement:
            return .framesAndShapes
        case .radialCenter, .radialUpperLeft, .radialUpperRight,
             .radialLowerLeft, .radialLowerRight, .convergingLines, .compoundCurve:
            return .depthAndCurves
        }
    }

    public var supportsOrientationFlip: Bool {
        switch self {
        case .goldenSpiral, .goldenTriangle, .harmoniousTriangle,
             .lArrangement, .compoundCurve, .triangleV:
            return true
        default:
            return false
        }
    }

    /// Clean English technical name (compact, universal photography terminology).
    public var englishName: String {
        switch self {
        case .off: return "Off"
        case .ruleOfThirds: return "Rule of Thirds"
        case .centerVertical: return "Center Vertical"
        case .centerHorizontal: return "Center Horizontal"
        case .oneThirdVertical: return "1/3 Vertical"
        case .twoThirdsVertical: return "2/3 Vertical"
        case .oneThirdHorizontal: return "1/3 Horizontal"
        case .twoThirdsHorizontal: return "2/3 Horizontal"
        case .verticalThirds: return "Vertical Thirds"
        case .horizontalThirds: return "Horizontal Thirds"
        case .cross: return "Cross"
        case .grid4x4: return "4×4 Grid"
        case .goldenSpiral: return "Golden Spiral"
        case .phiGrid: return "Phi Grid"
        case .diagonalTopLeft: return "Diagonal \\"
        case .diagonalBottomLeft: return "Diagonal /"
        case .triangleV: return "Triangle / V"
        case .xDiagonal: return "X Diagonal"
        case .goldenTriangle: return "Golden Triangle"
        case .harmoniousTriangle: return "Harmonious Triangle"
        case .baroqueDiagonal: return "Baroque Diagonal"
        case .circle: return "Circle"
        case .frameInFrame: return "Frame in Frame"
        case .diamond: return "Diamond"
        case .lArrangement: return "L Arrangement"
        case .radialCenter: return "Radial"
        case .radialUpperLeft: return "Radial - Upper Left"
        case .radialUpperRight: return "Radial - Upper Right"
        case .radialLowerLeft: return "Radial - Lower Left"
        case .radialLowerRight: return "Radial - Lower Right"
        case .convergingLines: return "Converging Lines"
        case .compoundCurve: return "Compound Curve"
        }
    }

    /// Concise Vietnamese photography label for settings & live coaching descriptions.
    public var vietnameseName: String {
        switch self {
        case .off: return "Tắt"
        case .ruleOfThirds: return "Quy tắc 1/3"
        case .centerVertical: return "Trục dọc giữa"
        case .centerHorizontal: return "Trục ngang giữa"
        case .oneThirdVertical: return "Đường dọc 1/3 trái"
        case .twoThirdsVertical: return "Đường dọc 2/3 phải"
        case .oneThirdHorizontal: return "Đường ngang 1/3 trên"
        case .twoThirdsHorizontal: return "Đường ngang 2/3 dưới"
        case .verticalThirds: return "Hai đường dọc 1/3"
        case .horizontalThirds: return "Hai đường ngang 1/3"
        case .cross: return "Chữ thập tâm"
        case .grid4x4: return "Lưới 4×4"
        case .goldenSpiral: return "Xoắn ốc vàng"
        case .phiGrid: return "Lưới tỷ lệ vàng"
        case .diagonalTopLeft: return "Đường chéo \\"
        case .diagonalBottomLeft: return "Đường chéo /"
        case .triangleV: return "Tam giác chữ V"
        case .xDiagonal: return "Chéo chữ X"
        case .goldenTriangle: return "Tam giác vàng"
        case .harmoniousTriangle: return "Tam giác hài hòa"
        case .baroqueDiagonal: return "Đường chéo Baroque"
        case .circle: return "Khung tròn tâm"
        case .frameInFrame: return "Khung trong khung"
        case .diamond: return "Hình thoi"
        case .lArrangement: return "Bố cục chữ L"
        case .radialCenter: return "Tia hội tụ tâm"
        case .radialUpperLeft: return "Tia góc trên trái"
        case .radialUpperRight: return "Tia góc trên phải"
        case .radialLowerLeft: return "Tia góc dưới trái"
        case .radialLowerRight: return "Tia góc dưới phải"
        case .convergingLines: return "Đường hội tụ"
        case .compoundCurve: return "Đường cong chữ S"
        }
    }

    /// Short compact badge shown on drawer tiles or top AI Compose 2 pill.
    public var shortLabel: String {
        switch self {
        case .off: return "Tắt"
        case .ruleOfThirds: return "1/3"
        case .centerVertical: return "Dọc giữa"
        case .centerHorizontal: return "Ngang giữa"
        case .oneThirdVertical: return "1/3 Dọc"
        case .twoThirdsVertical: return "2/3 Dọc"
        case .oneThirdHorizontal: return "1/3 Ngang"
        case .twoThirdsHorizontal: return "2/3 Ngang"
        case .verticalThirds: return "Dọc 1/3"
        case .horizontalThirds: return "Ngang 1/3"
        case .cross: return "Tâm +"
        case .grid4x4: return "4×4"
        case .goldenSpiral: return "Xoắn ốc"
        case .phiGrid: return "Phi Grid"
        case .diagonalTopLeft: return "Chéo \\"
        case .diagonalBottomLeft: return "Chéo /"
        case .triangleV: return "Tam giác V"
        case .xDiagonal: return "Chéo X"
        case .goldenTriangle: return "Tam giác vàng"
        case .harmoniousTriangle: return "Tam giác hài hòa"
        case .baroqueDiagonal: return "Baroque"
        case .circle: return "Khung tròn"
        case .frameInFrame: return "Khung lồng"
        case .diamond: return "Hình thoi"
        case .lArrangement: return "Chữ L"
        case .radialCenter: return "Tia tâm"
        case .radialUpperLeft: return "Tia trên trái"
        case .radialUpperRight: return "Tia trên phải"
        case .radialLowerLeft: return "Tia dưới trái"
        case .radialLowerRight: return "Tia dưới phải"
        case .convergingLines: return "Hội tụ"
        case .compoundCurve: return "Cong S"
        }
    }

    /// Fuzzy parser for Cloud AI JSON strings or user presets.
    public static func match(from raw: String) -> CompositionGuideline {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = CompositionGuideline(rawValue: trimmed) { return exact }
        let lower = trimmed.lowercased()
        if let byName = allVisibleCases.first(where: { $0.englishName.lowercased() == lower }) {
            return byName
        }
        if lower.contains("1/3 vertical") || lower.contains("one_third_vertical") || lower.contains("left third") {
            return .oneThirdVertical
        }
        if lower.contains("2/3 vertical") || lower.contains("two_thirds_vertical") || lower.contains("right third") {
            return .twoThirdsVertical
        }
        if lower.contains("1/3 horizontal") || lower.contains("one_third_horizontal") || lower.contains("upper third") {
            return .oneThirdHorizontal
        }
        if lower.contains("2/3 horizontal") || lower.contains("two_thirds_horizontal") || lower.contains("lower third") {
            return .twoThirdsHorizontal
        }
        if lower.contains("center vertical") || lower.contains("vertical center") { return .centerVertical }
        if lower.contains("center horizontal") || lower.contains("horizontal center") { return .centerHorizontal }
        if lower.contains("vertical thirds") { return .verticalThirds }
        if lower.contains("horizontal thirds") { return .horizontalThirds }
        if lower.contains("4x4") || lower.contains("4×4") { return .grid4x4 }
        if lower.contains("cross") { return .cross }
        if lower.contains("spiral") || lower.contains("fibonacci") { return .goldenSpiral }
        if lower.contains("phi") || lower.contains("golden ratio") { return .phiGrid }
        if lower.contains("golden triangle") { return .goldenTriangle }
        if lower.contains("harmonious") { return .harmoniousTriangle }
        if lower.contains("baroque") { return .baroqueDiagonal }
        if lower.contains("x diagonal") || lower.contains("x_diagonal") { return .xDiagonal }
        if lower.contains("triangle") || lower.contains("pyramid") || lower == "v" || lower.hasSuffix(" v") || lower.contains(" v ") || lower.contains("triangle_v") { return .triangleV }
        if lower.contains("diagonal /") || lower.contains("slash") { return .diagonalBottomLeft }
        if lower.contains("diagonal \\") || lower.contains("backslash") || lower.contains("diagonal") { return .diagonalTopLeft }
        if lower.contains("frame in frame") || lower.contains("frame_in_frame") || lower.contains("portal") { return .frameInFrame }
        if lower.contains("diamond") { return .diamond }
        if lower.contains("l arrangement") || lower.contains("l-shape") || lower.contains("l_arrangement") { return .lArrangement }
        if lower.contains("circle") { return .circle }
        if lower.contains("upper left") { return .radialUpperLeft }
        if lower.contains("upper right") { return .radialUpperRight }
        if lower.contains("lower left") { return .radialLowerLeft }
        if lower.contains("lower right") { return .radialLowerRight }
        if lower.contains("radial") { return .radialCenter }
        if lower.contains("converg") || lower.contains("leading") || lower.contains("vanishing") { return .convergingLines }
        if lower.contains("curve") || lower.contains("s-curve") || lower.contains("compound") { return .compoundCurve }
        if lower.contains("third") { return .ruleOfThirds }
        return .ruleOfThirds
    }
}

// MARK: - Normalized Pure-Math Geometry Primitives (Shared by Viewfinder, Picker, AI Compose 2, Tests)

public struct GuidelineLineSegment: Sendable, Equatable {
    public let start: CGPoint
    public let end: CGPoint

    public init(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
        self.start = CGPoint(x: x1, y: y1)
        self.end = CGPoint(x: x2, y: y2)
    }

    public init(start: CGPoint, end: CGPoint) {
        self.start = start
        self.end = end
    }
}

public struct GuidelineCubicCurve: Sendable, Equatable {
    public let start: CGPoint
    public let control1: CGPoint
    public let control2: CGPoint
    public let end: CGPoint

    public init(start: CGPoint, control1: CGPoint, control2: CGPoint, end: CGPoint) {
        self.start = start
        self.control1 = control1
        self.control2 = control2
        self.end = end
    }
}

public struct GuidelineEllipse: Sendable, Equatable {
    public let rect: CGRect
    public init(rect: CGRect) { self.rect = rect }
}

public struct GuidelineGeometrySpec: Sendable {
    public let segments: [GuidelineLineSegment]
    public let curves: [GuidelineCubicCurve]
    public let rects: [CGRect]
    public let ellipses: [GuidelineEllipse]
    /// Key visual focal anchors in normalized `[0, 1] x [0, 1]` coordinates (top-left origin).
    public let anchors: [CGPoint]
    /// Primary alignment line axis hint (used by AI Compose 2 to compute exact alignment distance).
    public let alignmentSegments: [GuidelineLineSegment]

    public var isEmpty: Bool {
        segments.isEmpty && curves.isEmpty && rects.isEmpty && ellipses.isEmpty
    }
}

public enum CompositionGuidelineGeometry {
    private static let phiLow: CGFloat = 0.381966011
    private static let phiHigh: CGFloat = 0.618033989
    private static let third1: CGFloat = 1.0 / 3.0
    private static let third2: CGFloat = 2.0 / 3.0

    /// Generates pure normalized `[0, 1] x [0, 1]` geometry for any of the 31 guidelines.
    public static func spec(
        for guideline: CompositionGuideline,
        orientation: CompositionGuidelineOrientation = .normal
    ) -> GuidelineGeometrySpec {
        let base = baseSpec(for: guideline)
        guard orientation != .normal && guideline.supportsOrientationFlip else {
            return base
        }
        let segs = base.segments.map {
            GuidelineLineSegment(start: orientation.transform($0.start), end: orientation.transform($0.end))
        }
        let crvs = base.curves.map {
            GuidelineCubicCurve(
                start: orientation.transform($0.start),
                control1: orientation.transform($0.control1),
                control2: orientation.transform($0.control2),
                end: orientation.transform($0.end)
            )
        }
        let rcts = base.rects.map { rect -> CGRect in
            let p1 = orientation.transform(CGPoint(x: rect.minX, y: rect.minY))
            let p2 = orientation.transform(CGPoint(x: rect.maxX, y: rect.maxY))
            return CGRect(
                x: min(p1.x, p2.x),
                y: min(p1.y, p2.y),
                width: abs(p2.x - p1.x),
                height: abs(p2.y - p1.y)
            )
        }
        let ells = base.ellipses.map { ell -> GuidelineEllipse in
            let p1 = orientation.transform(CGPoint(x: ell.rect.minX, y: ell.rect.minY))
            let p2 = orientation.transform(CGPoint(x: ell.rect.maxX, y: ell.rect.maxY))
            return GuidelineEllipse(rect: CGRect(
                x: min(p1.x, p2.x),
                y: min(p1.y, p2.y),
                width: abs(p2.x - p1.x),
                height: abs(p2.y - p1.y)
            ))
        }
        let ancs = base.anchors.map { orientation.transform($0) }
        let alignSegs = base.alignmentSegments.map {
            GuidelineLineSegment(start: orientation.transform($0.start), end: orientation.transform($0.end))
        }
        return GuidelineGeometrySpec(
            segments: segs,
            curves: crvs,
            rects: rcts,
            ellipses: ells,
            anchors: ancs,
            alignmentSegments: alignSegs
        )
    }

    /// Shortest normalized distance from point `p` to a segment `[a, b]`.
    public static func distancePointToSegment(_ p: CGPoint, _ seg: GuidelineLineSegment) -> CGFloat {
        let dx = seg.end.x - seg.start.x
        let dy = seg.end.y - seg.start.y
        let lenSq = dx * dx + dy * dy
        guard lenSq > 1e-9 else { return hypot(p.x - seg.start.x, p.y - seg.start.y) }
        let t = max(0, min(1, ((p.x - seg.start.x) * dx + (p.y - seg.start.y) * dy) / lenSq))
        let projX = seg.start.x + t * dx
        let projY = seg.start.y + t * dy
        return hypot(p.x - projX, p.y - projY)
    }

    /// Computes normalized geometric alignment distance (`0` = dead-on, `> 0.25` = far) from a subject
    /// anchor point to the ideal focal anchor or line of the given guideline.
    public static func alignmentError(
        subjectAnchor: CGPoint,
        guideline: CompositionGuideline,
        orientation: CompositionGuidelineOrientation = .normal
    ) -> Double {
        let s = spec(for: guideline, orientation: orientation)
        let anchorMin: CGFloat = s.anchors.map { hypot(subjectAnchor.x - $0.x, subjectAnchor.y - $0.y) }.min() ?? 0.5
        if s.alignmentSegments.isEmpty {
            return Double(anchorMin)
        }
        let segMin: CGFloat = s.alignmentSegments.map { distancePointToSegment(subjectAnchor, $0) }.min() ?? anchorMin
        // Blend anchor proximity + line proximity so linear rules (e.g. 1/3 Vertical) reward
        // landing cleanly along the line while still preferring balanced vertical placement.
        return Double(min(anchorMin, segMin * 0.72 + anchorMin * 0.28))
    }

    /// Returns the nearest ideal anchor point on this guideline for a given subject position.
    public static func nearestAnchor(
        to point: CGPoint,
        guideline: CompositionGuideline,
        orientation: CompositionGuidelineOrientation = .normal
    ) -> CGPoint {
        let s = spec(for: guideline, orientation: orientation)
        guard !s.anchors.isEmpty else { return CGPoint(x: 0.5, y: 0.5) }
        return s.anchors.min {
            hypot($0.x - point.x, $0.y - point.y) < hypot($1.x - point.x, $1.y - point.y)
        } ?? CGPoint(x: 0.5, y: 0.5)
    }

    // MARK: - Exact Geometry Definitions for All 31 Guidelines

    private static func baseSpec(for guideline: CompositionGuideline) -> GuidelineGeometrySpec {
        switch guideline {
        case .off:
            return GuidelineGeometrySpec(segments: [], curves: [], rects: [], ellipses: [], anchors: [], alignmentSegments: [])

        // --- 1. Grids & Lines ---
        case .ruleOfThirds:
            let segs = [
                GuidelineLineSegment(third1, 0, third1, 1),
                GuidelineLineSegment(third2, 0, third2, 1),
                GuidelineLineSegment(0, third1, 1, third1),
                GuidelineLineSegment(0, third2, 1, third2)
            ]
            let anchors = [
                CGPoint(x: third1, y: third1), CGPoint(x: third2, y: third1),
                CGPoint(x: third1, y: third2), CGPoint(x: third2, y: third2)
            ]
            return GuidelineGeometrySpec(segments: segs, curves: [], rects: [], ellipses: [], anchors: anchors, alignmentSegments: segs)

        case .centerVertical:
            let segs = [GuidelineLineSegment(0.5, 0, 0.5, 1)]
            let anchors = [CGPoint(x: 0.5, y: 0.45), CGPoint(x: 0.5, y: 0.5)]
            return GuidelineGeometrySpec(segments: segs, curves: [], rects: [], ellipses: [], anchors: anchors, alignmentSegments: segs)

        case .centerHorizontal:
            let segs = [GuidelineLineSegment(0, 0.5, 1, 0.5)]
            let anchors = [CGPoint(x: 0.5, y: 0.5), CGPoint(x: third1, y: 0.5), CGPoint(x: third2, y: 0.5)]
            return GuidelineGeometrySpec(segments: segs, curves: [], rects: [], ellipses: [], anchors: anchors, alignmentSegments: segs)

        case .oneThirdVertical:
            let segs = [GuidelineLineSegment(third1, 0, third1, 1)]
            let anchors = [CGPoint(x: third1, y: 0.48), CGPoint(x: third1, y: third1), CGPoint(x: third1, y: third2)]
            return GuidelineGeometrySpec(segments: segs, curves: [], rects: [], ellipses: [], anchors: anchors, alignmentSegments: segs)

        case .twoThirdsVertical:
            let segs = [GuidelineLineSegment(third2, 0, third2, 1)]
            let anchors = [CGPoint(x: third2, y: 0.48), CGPoint(x: third2, y: third1), CGPoint(x: third2, y: third2)]
            return GuidelineGeometrySpec(segments: segs, curves: [], rects: [], ellipses: [], anchors: anchors, alignmentSegments: segs)

        case .oneThirdHorizontal:
            let segs = [GuidelineLineSegment(0, third1, 1, third1)]
            let anchors = [CGPoint(x: 0.5, y: third1), CGPoint(x: third1, y: third1), CGPoint(x: third2, y: third1)]
            return GuidelineGeometrySpec(segments: segs, curves: [], rects: [], ellipses: [], anchors: anchors, alignmentSegments: segs)

        case .twoThirdsHorizontal:
            let segs = [GuidelineLineSegment(0, third2, 1, third2)]
            let anchors = [CGPoint(x: 0.5, y: third2), CGPoint(x: third1, y: third2), CGPoint(x: third2, y: third2)]
            return GuidelineGeometrySpec(segments: segs, curves: [], rects: [], ellipses: [], anchors: anchors, alignmentSegments: segs)

        case .verticalThirds:
            let segs = [
                GuidelineLineSegment(third1, 0, third1, 1),
                GuidelineLineSegment(third2, 0, third2, 1)
            ]
            let anchors = [CGPoint(x: third1, y: 0.5), CGPoint(x: third2, y: 0.5)]
            return GuidelineGeometrySpec(segments: segs, curves: [], rects: [], ellipses: [], anchors: anchors, alignmentSegments: segs)

        case .horizontalThirds:
            let segs = [
                GuidelineLineSegment(0, third1, 1, third1),
                GuidelineLineSegment(0, third2, 1, third2)
            ]
            let anchors = [CGPoint(x: 0.5, y: third1), CGPoint(x: 0.5, y: third2)]
            return GuidelineGeometrySpec(segments: segs, curves: [], rects: [], ellipses: [], anchors: anchors, alignmentSegments: segs)

        case .cross:
            let segs = [
                GuidelineLineSegment(0.5, 0, 0.5, 1),
                GuidelineLineSegment(0, 0.5, 1, 0.5)
            ]
            return GuidelineGeometrySpec(segments: segs, curves: [], rects: [], ellipses: [], anchors: [CGPoint(x: 0.5, y: 0.5)], alignmentSegments: segs)

        case .grid4x4:
            var segs: [GuidelineLineSegment] = []
            for i in 1...3 {
                let f = CGFloat(i) / 4.0
                segs.append(GuidelineLineSegment(f, 0, f, 1))
                segs.append(GuidelineLineSegment(0, f, 1, f))
            }
            let anchors = [
                CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.75, y: 0.25),
                CGPoint(x: 0.5, y: 0.5),
                CGPoint(x: 0.25, y: 0.75), CGPoint(x: 0.75, y: 0.75)
            ]
            return GuidelineGeometrySpec(segments: segs, curves: [], rects: [], ellipses: [], anchors: anchors, alignmentSegments: segs)

        // --- 2. Golden Ratio ---
        case .goldenSpiral:
            // Classic 6-stage Fibonacci subdivision in normalized [0, 1] frame,
            // eye converging cleanly at ~(0.7236, 0.7236).
            let k: CGFloat = 0.5522847498 // cubic Bezier quarter-circle constant
            let r1: CGFloat = phiHigh            // 0.618034
            let r2: CGFloat = 1.0 - r1           // 0.381966
            let r3: CGFloat = r1 - r2            // 0.236068
            let r4: CGFloat = r2 - r3            // 0.145898
            let r5: CGFloat = r3 - r4            // 0.090170

            // Subtle Fibonacci rectangle partition lines
            let x1 = r1
            let y1 = r2
            let x2 = 1.0 - r3
            let y2 = 1.0 - r4
            let x3 = x1 + r5
            let segs = [
                GuidelineLineSegment(x1, 0, x1, 1),
                GuidelineLineSegment(x1, y1, 1, y1),
                GuidelineLineSegment(x2, y1, x2, 1),
                GuidelineLineSegment(x1, y2, x2, y2),
                GuidelineLineSegment(x3, y1, x3, y2)
            ]

            // Quarter-ellipse cubic curves tracing continuous Fibonacci spiral into eye ~(0.7236, 0.7236)
            let c1 = GuidelineCubicCurve(
                start: CGPoint(x: 0, y: 1),
                control1: CGPoint(x: 0, y: 1 - k),
                control2: CGPoint(x: x1 * (1 - k), y: 0),
                end: CGPoint(x: x1, y: 0)
            )
            let c2 = GuidelineCubicCurve(
                start: CGPoint(x: x1, y: 0),
                control1: CGPoint(x: x1 + (1 - x1) * k, y: 0),
                control2: CGPoint(x: 1, y: y1 * (1 - k)),
                end: CGPoint(x: 1, y: y1)
            )
            let c3 = GuidelineCubicCurve(
                start: CGPoint(x: 1, y: y1),
                control1: CGPoint(x: 1, y: y1 + (1 - y1) * k),
                control2: CGPoint(x: x2 + (1 - x2) * k, y: 1),
                end: CGPoint(x: x2, y: 1)
            )
            let c4 = GuidelineCubicCurve(
                start: CGPoint(x: x2, y: 1),
                control1: CGPoint(x: x2 - (x2 - x1) * k, y: 1),
                control2: CGPoint(x: x1, y: y2 + (1 - y2) * k),
                end: CGPoint(x: x1, y: y2)
            )
            let c5 = GuidelineCubicCurve(
                start: CGPoint(x: x1, y: y2),
                control1: CGPoint(x: x1, y: y2 - (y2 - y1) * k),
                control2: CGPoint(x: x3 - (x3 - x1) * k, y: y1),
                end: CGPoint(x: x3, y: y1)
            )
            let eye = CGPoint(x: 0.7236, y: 0.6910)
            return GuidelineGeometrySpec(
                segments: segs,
                curves: [c1, c2, c3, c4, c5],
                rects: [],
                ellipses: [],
                anchors: [eye],
                alignmentSegments: []
            )

        case .phiGrid:
            let segs = [
                GuidelineLineSegment(phiLow, 0, phiLow, 1),
                GuidelineLineSegment(phiHigh, 0, phiHigh, 1),
                GuidelineLineSegment(0, phiLow, 1, phiLow),
                GuidelineLineSegment(0, phiHigh, 1, phiHigh)
            ]
            let anchors = [
                CGPoint(x: phiLow, y: phiLow), CGPoint(x: phiHigh, y: phiLow),
                CGPoint(x: phiLow, y: phiHigh), CGPoint(x: phiHigh, y: phiHigh)
            ]
            return GuidelineGeometrySpec(segments: segs, curves: [], rects: [], ellipses: [], anchors: anchors, alignmentSegments: segs)

        // --- 3. Diagonals ---
        case .diagonalTopLeft:
            let segs = [GuidelineLineSegment(0, 0, 1, 1)]
            let anchors = [CGPoint(x: third1, y: third1), CGPoint(x: 0.5, y: 0.5), CGPoint(x: third2, y: third2)]
            return GuidelineGeometrySpec(segments: segs, curves: [], rects: [], ellipses: [], anchors: anchors, alignmentSegments: segs)

        case .diagonalBottomLeft:
            let segs = [GuidelineLineSegment(0, 1, 1, 0)]
            let anchors = [CGPoint(x: third1, y: third2), CGPoint(x: 0.5, y: 0.5), CGPoint(x: third2, y: third1)]
            return GuidelineGeometrySpec(segments: segs, curves: [], rects: [], ellipses: [], anchors: anchors, alignmentSegments: segs)

        case .triangleV:
            // Classic pyramid / V composition peaking near upper center
            let apex = CGPoint(x: 0.5, y: 0.14)
            let segs = [
                GuidelineLineSegment(0, 1, apex.x, apex.y),
                GuidelineLineSegment(apex.x, apex.y, 1, 1)
            ]
            let anchors = [CGPoint(x: 0.5, y: 0.42), CGPoint(x: 0.5, y: 0.56), apex]
            return GuidelineGeometrySpec(segments: segs, curves: [], rects: [], ellipses: [], anchors: anchors, alignmentSegments: segs)

        case .xDiagonal:
            let segs = [
                GuidelineLineSegment(0, 0, 1, 1),
                GuidelineLineSegment(0, 1, 1, 0)
            ]
            return GuidelineGeometrySpec(segments: segs, curves: [], rects: [], ellipses: [], anchors: [CGPoint(x: 0.5, y: 0.5)], alignmentSegments: segs)

        case .goldenTriangle:
            // Main diagonal (0,1)->(1,0) + two perpendicular altitudes from (0,0) and (1,1).
            // Foot of altitude from (0,0) to x + y = 1 is (0.382, 0.618) in 3:4-proportional projection.
            let pTop = CGPoint(x: 0.36, y: 0.64)
            let pBot = CGPoint(x: 0.64, y: 0.36)
            let segs = [
                GuidelineLineSegment(0, 1, 1, 0),
                GuidelineLineSegment(0, 0, pTop.x, pTop.y),
                GuidelineLineSegment(1, 1, pBot.x, pBot.y)
            ]
            return GuidelineGeometrySpec(segments: segs, curves: [], rects: [], ellipses: [], anchors: [pTop, pBot], alignmentSegments: segs)

        case .harmoniousTriangle:
            // Parallel harmonic diagonals (classic Renaissance armature)
            let segs = [
                GuidelineLineSegment(0, 1, 1, 0),
                GuidelineLineSegment(0, 0.56, 0.56, 0),
                GuidelineLineSegment(0.44, 1, 1, 0.44),
                GuidelineLineSegment(0, 0, 0.56, 1),
                GuidelineLineSegment(0.44, 0, 1, 1)
            ]
            let anchors = [CGPoint(x: 0.36, y: 0.64), CGPoint(x: 0.64, y: 0.36), CGPoint(x: 0.5, y: 0.5)]
            return GuidelineGeometrySpec(segments: segs, curves: [], rects: [], ellipses: [], anchors: anchors, alignmentSegments: Array(segs.prefix(3)))

        case .baroqueDiagonal:
            // Dynamic Baroque diagonal ascending left-bottom to right-top + secondary reciprocal
            let segs = [
                GuidelineLineSegment(0, 1, 1, 0),
                GuidelineLineSegment(0, 0.38, 0.62, 1),
                GuidelineLineSegment(0.38, 0, 1, 0.62)
            ]
            let anchors = [CGPoint(x: 0.38, y: 0.62), CGPoint(x: 0.62, y: 0.38)]
            return GuidelineGeometrySpec(segments: segs, curves: [], rects: [], ellipses: [], anchors: anchors, alignmentSegments: [segs[0]])

        // --- 4. Frames & Shapes ---
        case .circle:
            // Centered proportional circle (rendered using true aspect circle in PathBuilder)
            let ell = GuidelineEllipse(rect: CGRect(x: 0.16, y: 0.16, width: 0.68, height: 0.68))
            return GuidelineGeometrySpec(segments: [], curves: [], rects: [], ellipses: [ell], anchors: [CGPoint(x: 0.5, y: 0.5)], alignmentSegments: [])

        case .frameInFrame:
            let r1 = CGRect(x: 0.12, y: 0.12, width: 0.76, height: 0.76)
            let r2 = CGRect(x: 0.24, y: 0.24, width: 0.52, height: 0.52)
            return GuidelineGeometrySpec(segments: [], curves: [], rects: [r1, r2], ellipses: [], anchors: [CGPoint(x: 0.5, y: 0.5)], alignmentSegments: [])

        case .diamond:
            let segs = [
                GuidelineLineSegment(0.5, 0.06, 0.94, 0.5),
                GuidelineLineSegment(0.94, 0.5, 0.5, 0.94),
                GuidelineLineSegment(0.5, 0.94, 0.06, 0.5),
                GuidelineLineSegment(0.06, 0.5, 0.5, 0.06)
            ]
            return GuidelineGeometrySpec(segments: segs, curves: [], rects: [], ellipses: [], anchors: [CGPoint(x: 0.5, y: 0.5)], alignmentSegments: segs)

        case .lArrangement:
            // L-shaped foreground/base framing along left third & lower third
            let segs = [
                GuidelineLineSegment(0.24, 0.14, 0.24, 0.76),
                GuidelineLineSegment(0.24, 0.76, 0.86, 0.76)
            ]
            let anchors = [CGPoint(x: 0.24, y: 0.76), CGPoint(x: 0.62, y: 0.42)]
            return GuidelineGeometrySpec(segments: segs, curves: [], rects: [], ellipses: [], anchors: anchors, alignmentSegments: segs)

        // --- 5. Depth & Curves ---
        case .radialCenter:
            return radialSpec(hub: CGPoint(x: 0.5, y: 0.5))

        case .radialUpperLeft:
            return radialSpec(hub: CGPoint(x: third1, y: third1))

        case .radialUpperRight:
            return radialSpec(hub: CGPoint(x: third2, y: third1))

        case .radialLowerLeft:
            return radialSpec(hub: CGPoint(x: third1, y: third2))

        case .radialLowerRight:
            return radialSpec(hub: CGPoint(x: third2, y: third2))

        case .convergingLines:
            let vp = CGPoint(x: 0.5, y: 0.34)
            let segs = [
                GuidelineLineSegment(vp.x, vp.y, 0.0, 1.0),
                GuidelineLineSegment(vp.x, vp.y, 0.28, 1.0),
                GuidelineLineSegment(vp.x, vp.y, 0.72, 1.0),
                GuidelineLineSegment(vp.x, vp.y, 1.0, 1.0)
            ]
            return GuidelineGeometrySpec(segments: segs, curves: [], rects: [], ellipses: [], anchors: [vp, CGPoint(x: 0.5, y: 0.56)], alignmentSegments: segs)

        case .compoundCurve:
            // Graceful S-curve leading from bottom-left through center to top-right
            let c1 = GuidelineCubicCurve(
                start: CGPoint(x: 0.34, y: 0.92),
                control1: CGPoint(x: 0.80, y: 0.76),
                control2: CGPoint(x: 0.20, y: 0.24),
                end: CGPoint(x: 0.66, y: 0.08)
            )
            let anchors = [CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.60, y: 0.26), CGPoint(x: 0.40, y: 0.74)]
            return GuidelineGeometrySpec(segments: [], curves: [c1], rects: [], ellipses: [], anchors: anchors, alignmentSegments: [])
        }
    }

    private static func radialSpec(hub: CGPoint) -> GuidelineGeometrySpec {
        let targets: [CGPoint] = [
            CGPoint(x: 0, y: 0), CGPoint(x: 0.5, y: 0), CGPoint(x: 1, y: 0),
            CGPoint(x: 1, y: 0.5), CGPoint(x: 1, y: 1),
            CGPoint(x: 0.5, y: 1), CGPoint(x: 0, y: 1), CGPoint(x: 0, y: 0.5)
        ]
        let segs = targets.map { GuidelineLineSegment(start: hub, end: $0) }
        return GuidelineGeometrySpec(segments: segs, curves: [], rects: [], ellipses: [], anchors: [hub], alignmentSegments: segs)
    }
}

// MARK: - SwiftUI Vector Path Renderer (Retina-Sharp at Both Viewfinder & Picker Thumbnail Sizes)

#if canImport(SwiftUI)
public enum CompositionGuidelinePathBuilder {
    public static func path(
        for guideline: CompositionGuideline,
        in size: CGSize,
        orientation: CompositionGuidelineOrientation = .normal,
        inset: CGFloat = 0
    ) -> Path {
        let w = max(1, size.width - inset * 2)
        let h = max(1, size.height - inset * 2)
        let ox = inset
        let oy = inset

        func pt(_ p: CGPoint) -> CGPoint {
            CGPoint(x: ox + p.x * w, y: oy + p.y * h)
        }

        let spec = CompositionGuidelineGeometry.spec(for: guideline, orientation: orientation)
        return Path { path in
            for seg in spec.segments {
                path.move(to: pt(seg.start))
                path.addLine(to: pt(seg.end))
            }
            for curve in spec.curves {
                path.move(to: pt(curve.start))
                path.addCurve(
                    to: pt(curve.end),
                    control1: pt(curve.control1),
                    control2: pt(curve.control2)
                )
            }
            for rect in spec.rects {
                let r = CGRect(
                    x: ox + rect.minX * w,
                    y: oy + rect.minY * h,
                    width: rect.width * w,
                    height: rect.height * h
                )
                path.addRect(r)
            }
            for ell in spec.ellipses {
                if guideline == .circle {
                    // Render true optical circle proportional to the shorter side
                    let d = min(w, h) * ell.rect.width
                    let cx = ox + ell.rect.midX * w
                    let cy = oy + ell.rect.midY * h
                    path.addEllipse(in: CGRect(x: cx - d * 0.5, y: cy - d * 0.5, width: d, height: d))
                } else {
                    let r = CGRect(
                        x: ox + ell.rect.minX * w,
                        y: oy + ell.rect.minY * h,
                        width: ell.rect.width * w,
                        height: ell.rect.height * h
                    )
                    path.addEllipse(in: r)
                }
            }
        }
    }
}

/// Hairline Viewfinder Guideline Overlay rendering all 31 photography guidelines at 60/120fps.
public struct ExpandedViewfinderGuidelineOverlayView: View {
    public let guideline: CompositionGuideline
    public let orientation: CompositionGuidelineOrientation
    public let size: CGSize
    public var accentColor: Color = .white
    public var lineOpacity: Double = 0.48
    public var lineWidth: CGFloat = 0.72

    public init(
        guideline: CompositionGuideline,
        orientation: CompositionGuidelineOrientation = .normal,
        size: CGSize,
        accentColor: Color = .white,
        lineOpacity: Double = 0.48,
        lineWidth: CGFloat = 0.72
    ) {
        self.guideline = guideline
        self.orientation = orientation
        self.size = size
        self.accentColor = accentColor
        self.lineOpacity = lineOpacity
        self.lineWidth = lineWidth
    }

    public var body: some View {
        let vectorPath = CompositionGuidelinePathBuilder.path(
            for: guideline,
            in: size,
            orientation: orientation
        )
        ZStack {
            vectorPath
                .stroke(
                    Color.black.opacity(min(0.34, lineOpacity * 0.58)),
                    style: StrokeStyle(lineWidth: lineWidth + 0.9, lineCap: .round, lineJoin: .round)
                )
            vectorPath
                .stroke(
                    accentColor.opacity(lineOpacity),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
                )
        }
        .allowsHitTesting(false)
    }
}
#endif
