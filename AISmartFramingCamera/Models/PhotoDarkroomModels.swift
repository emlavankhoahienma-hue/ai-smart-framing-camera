import Foundation
import CoreGraphics

// MARK: - Darkroom Navigation Tabs (5-Tab Clean Architecture)
public enum PhotoDarkroomMainTab: String, CaseIterable, Identifiable, Sendable {
    case looks = "Màu"
    case adjust = "Chỉnh"
    case effects = "Hiệu ứng"
    case aiEdit = "Sửa AI"
    case crop = "Cắt"

    public var id: String { rawValue }

    public var iconName: String {
        switch self {
        case .looks: return "film"
        case .adjust: return "slider.horizontal.3"
        case .effects: return "circle.grid.2x1"
        case .aiEdit: return "wand.and.stars"
        case .crop: return "crop"
        }
    }
}

// MARK: - Local AI Brush Erase / Prompt Edit Models (Lightweight & iPhone XS RAM-Safe)
public struct PhotoAIBrushStroke: Identifiable, Equatable, Sendable {
    public let id: UUID
    /// Normalized points in [0, 1] x [0, 1] relative to photo dimensions (top-left origin).
    public var points: [CGPoint]
    /// Brush diameter as a fraction of the photo's shorter side (0.015 ... 0.22).
    public var normalizedRadius: CGFloat
    /// True = erase from mask, False = paint into mask.
    public var isEraser: Bool

    public init(
        id: UUID = UUID(),
        points: [CGPoint],
        normalizedRadius: CGFloat,
        isEraser: Bool = false
    ) {
        self.id = id
        self.points = points
        self.normalizedRadius = max(0.008, min(0.24, normalizedRadius))
        self.isEraser = isEraser
    }
}

public struct PhotoAIEditPatch: Identifiable, @unchecked Sendable {
    public let id: UUID
    /// Exact pixel rect inside the full-resolution photo where `patchImage` seamlessly replaces content.
    public let cropRectPx: CGRect
    /// Full-resolution pixel size of the base photo this patch targets.
    public let targetPhotoSize: CGSize
    /// Seamlessly aligned & 4-level Laplacian-blended patch BGRA CGImage (typically 1-4MB, never full 48MP!).
    public let patchImage: CGImage
    /// Human-readable short description of the edit (e.g. "Xóa vật thể" or user's prompt).
    public let promptSummary: String
    /// Model identifier that produced the edit.
    public let modelUsed: String
    /// Unmasked context-ring NCC score verifying geometric alignment.
    public let ringNCC: Float

    public init(
        id: UUID = UUID(),
        cropRectPx: CGRect,
        targetPhotoSize: CGSize,
        patchImage: CGImage,
        promptSummary: String,
        modelUsed: String,
        ringNCC: Float
    ) {
        self.id = id
        self.cropRectPx = cropRectPx
        self.targetPhotoSize = targetPhotoSize
        self.patchImage = patchImage
        self.promptSummary = promptSummary
        self.modelUsed = modelUsed
        self.ringNCC = ringNCC
    }
}

public enum PhotoCropSubTool: String, CaseIterable, Identifiable, Sendable {
    case aspectRatio
    case straighten
    case rotate90
    case flipHorizontal

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .aspectRatio: return "TỶ LỆ"
        case .straighten: return "CÂN GÓC"
        case .rotate90: return "XOAY 90°"
        case .flipHorizontal: return "LẬT NGANG"
        }
    }
}

public enum PhotoLooksSubTab: String, CaseIterable, Identifiable, Sendable {
    case films = "PHIM"
    case recipes = "CÔNG THỨC"
    case mine = "CỦA TÔI"
    case favorites = "YÊU THÍCH"

    public var id: String { rawValue }
}

// MARK: - 14 Real Optical & Analog Effects (Matching Reference Video 1:1)
public enum PhotoEffectKind: String, CaseIterable, Identifiable, Sendable {
    case grain
    case vignette
    case halation
    case bloom
    case flare
    case leak
    case burn
    case expired
    case fade
    case dust
    case prism
    case star
    case date
    case frame

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .grain: return "GRAIN"
        case .vignette: return "VIGNETTE"
        case .halation: return "HALATION"
        case .bloom: return "BLOOM"
        case .flare: return "FLARE"
        case .leak: return "LEAK"
        case .burn: return "BURN"
        case .expired: return "EXPIRED"
        case .fade: return "FADE"
        case .dust: return "DUST"
        case .prism: return "PRISM"
        case .star: return "STAR"
        case .date: return "DATE"
        case .frame: return "FRAME"
        }
    }

    public var localizedSubtitle: String {
        switch self {
        case .grain: return "Hạt phim"
        case .vignette: return "Tối góc"
        case .halation: return "Quầng đỏ"
        case .bloom: return "Tỏa sáng"
        case .flare: return "Lóa nắng"
        case .leak: return "Lọt sáng"
        case .burn: return "Cháy mép"
        case .expired: return "Hết hạn"
        case .fade: return "Phai mờ"
        case .dust: return "Bụi phim"
        case .prism: return "Lăng kính"
        case .star: return "Sao sáng"
        case .date: return "Ngày giờ"
        case .frame: return "Khung ảnh"
        }
    }

    public var iconName: String {
        switch self {
        case .grain: return "circle.dotted"
        case .vignette: return "viewfinder"
        case .halation: return "flame"
        case .bloom: return "sparkle"
        case .flare: return "camera.aperture"
        case .leak: return "sunrise"
        case .burn: return "sun.max"
        case .expired: return "hourglass"
        case .fade: return "cloud"
        case .dust: return "smallcircle.filled.circle"
        case .prism: return "triangle"
        case .star: return "star"
        case .date: return "calendar"
        case .frame: return "photo.artframe"
        }
    }
}

// MARK: - 17 Real Pro Adjustment Tools (Apple Photos + Lightroom Darkroom Parity)
public enum PhotoToolKind: String, CaseIterable, Identifiable, Sendable {
    case crop
    case brilliance
    case exposure
    case highlights
    case shadows
    case contrast
    case brightness
    case blackPoint
    case whites
    case warmth
    case tint
    case saturation
    case vibrance
    case hsl
    case curves
    case detail
    case noiseReduction

    public var id: String { rawValue }

    /// The 16 color/tone/detail adjustment tools shown inside the `Chỉnh` tab in Apple Photos workflow order
    /// (`.crop` lives in its own dedicated `Cắt` tab).
    public static var adjustCases: [PhotoToolKind] {
        [
            .brilliance, .exposure, .highlights, .shadows,
            .contrast, .brightness, .blackPoint, .whites,
            .saturation, .vibrance, .warmth, .tint,
            .detail, .noiseReduction, .hsl, .curves
        ]
    }

    public var title: String {
        switch self {
        case .crop: return "CROP"
        case .brilliance: return "BRILLIANCE"
        case .exposure: return "EXPOSURE"
        case .warmth: return "WARMTH"
        case .tint: return "TINT"
        case .contrast: return "CONTRAST"
        case .brightness: return "BRIGHTNESS"
        case .blackPoint: return "BLACK POINT"
        case .whites: return "WHITES"
        case .highlights: return "HIGHLIGHTS"
        case .shadows: return "SHADOWS"
        case .saturation: return "SATURATION"
        case .vibrance: return "VIBRANCE"
        case .hsl: return "HSL"
        case .curves: return "CURVES"
        case .detail: return "DETAIL"
        case .noiseReduction: return "DENOISE"
        }
    }

    public var localizedSubtitle: String {
        switch self {
        case .crop: return "Cắt & Xoay"
        case .brilliance: return "Độ chói"
        case .exposure: return "Phơi sáng"
        case .warmth: return "Độ ấm"
        case .tint: return "Sắc độ"
        case .contrast: return "Tương phản"
        case .brightness: return "Độ sáng"
        case .blackPoint: return "Điểm đen"
        case .whites: return "Điểm trắng"
        case .highlights: return "Vùng sáng"
        case .shadows: return "Vùng tối"
        case .saturation: return "Bão hòa"
        case .vibrance: return "Rực rỡ"
        case .hsl: return "Màu HSL"
        case .curves: return "Đường cong"
        case .detail: return "Độ nét"
        case .noiseReduction: return "Khử nhiễu"
        }
    }

    public var iconName: String {
        switch self {
        case .crop: return "crop"
        case .brilliance: return "sun.max.circle"
        case .exposure: return "plusminus.circle"
        case .warmth: return "thermometer.medium"
        case .tint: return "eyedropper"
        case .contrast: return "circle.lefthalf.filled"
        case .brightness: return "sun.max.fill"
        case .blackPoint: return "circle.bottomhalf.filled"
        case .whites: return "circle.tophalf.filled"
        case .highlights: return "sun.min"
        case .shadows: return "moon"
        case .saturation: return "drop"
        case .vibrance: return "sparkles"
        case .hsl: return "paintpalette"
        case .curves: return "point.topleft.down.to.point.bottomright.curvepath"
        case .detail: return "viewfinder.circle"
        case .noiseReduction: return "aqi.medium"
        }
    }
}

// MARK: - Effect Sub-Styles
public enum PhotoFlareStyle: Int, CaseIterable, Identifiable, Codable, Sendable {
    case topLeftSun = 0
    case topRightSun = 1
    case anamorphicStreak = 2
    case opticalHalo = 3

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .topLeftSun: return "Nắng trái"
        case .topRightSun: return "Nắng phải"
        case .anamorphicStreak: return "Tia ngang"
        case .opticalHalo: return "Quầng tròn"
        }
    }
}

public enum PhotoBurnEdge: Int, CaseIterable, Identifiable, Codable, Sendable {
    case left = 0
    case right = 1
    case top = 2
    case bottom = 3

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .left: return "Mép trái"
        case .right: return "Mép phải"
        case .top: return "Mép trên"
        case .bottom: return "Mép dưới"
        }
    }
}

public enum PhotoPrismAxis: Int, CaseIterable, Identifiable, Codable, Sendable {
    case horizontal = 0
    case vertical = 1
    case diagonal = 2

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .horizontal: return "Ngang"
        case .vertical: return "Dọc"
        case .diagonal: return "Chéo"
        }
    }
}

public enum PhotoStarPoints: Int, CaseIterable, Identifiable, Codable, Sendable {
    case four = 4
    case six = 6

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .four: return "4 cánh"
        case .six: return "6 cánh"
        }
    }
}

public enum PhotoDateStampMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case off
    case classicQuartz
    case retroLED
    case compactSlanted

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .off: return "Tắt"
        case .classicQuartz: return "Quartz"
        case .retroLED: return "LED 90s"
        case .compactSlanted: return "Compact"
        }
    }

    public var isEnabled: Bool { self != .off }
}

public enum PhotoFrameStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case off
    case leicaWhite
    case studioBlack
    case filmBorderWhite
    case filmBorderBlack
    case polaroidClassic

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .off: return "Tắt"
        case .leicaWhite: return "Trắng Leica"
        case .studioBlack: return "Đen Studio"
        case .filmBorderWhite: return "Viền Trắng"
        case .filmBorderBlack: return "Viền Đen"
        case .polaroidClassic: return "Polaroid"
        }
    }

    public var isEnabled: Bool { self != .off }

    public var usesMasterWatermark: Bool {
        self == .leicaWhite || self == .studioBlack
    }
}

public enum PhotoFrameLogoOption: String, CaseIterable, Identifiable, Codable, Sendable {
    case alignStudio
    case appleIcon
    case aperturePro
    case customImage
    case none

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .alignStudio: return "Align Studio"
        case .appleIcon: return "Apple"
        case .aperturePro: return "Ống kính"
        case .customImage: return "Ảnh riêng"
        case .none: return "Ẩn logo"
        }
    }
}

// MARK: - Crop & Geometry State
public enum PhotoCropAspectRatio: String, CaseIterable, Identifiable, Codable, Sendable {
    case original = "Gốc"
    case free = "Tự do"
    case square = "1:1"
    case portrait4x5 = "4:5"
    case portrait3x4 = "3:4"
    case landscape4x3 = "4:3"
    case widescreen16x9 = "16:9"
    case vertical9x16 = "9:16"

    public var id: String { rawValue }

    /// Width / Height ratio (`nil` for `.original` or `.free`).
    public var numericRatio: Double? {
        switch self {
        case .original, .free: return nil
        case .square: return 1.0
        case .portrait4x5: return 4.0 / 5.0
        case .portrait3x4: return 3.0 / 4.0
        case .landscape4x3: return 4.0 / 3.0
        case .widescreen16x9: return 16.0 / 9.0
        case .vertical9x16: return 9.0 / 16.0
        }
    }
}

public struct PhotoCropState: Equatable, Codable, Sendable {
    public var aspectRatio: PhotoCropAspectRatio = .original
    /// Normalized crop rectangle in top-left image space `[0, 1] x [0, 1]`.
    public var cropX: Double = 0.0
    public var cropY: Double = 0.0
    public var cropWidth: Double = 1.0
    public var cropHeight: Double = 1.0
    /// Fine rotation angle in degrees (`-45 ... +45`).
    public var straightenDegrees: Double = 0.0
    /// Clockwise 90-degree increments (`0, 1, 2, 3`).
    public var quarterTurns: Int = 0
    /// Horizontal mirror flip.
    public var flipHorizontal: Bool = false
    /// Locks aspect ratio to the original photo's aspect when explicitly chosen from the ratio picker.
    public var lockOriginalAspect: Bool = false

    public static let identity = PhotoCropState()

    public init(
        aspectRatio: PhotoCropAspectRatio = .original,
        cropX: Double = 0.0,
        cropY: Double = 0.0,
        cropWidth: Double = 1.0,
        cropHeight: Double = 1.0,
        straightenDegrees: Double = 0.0,
        quarterTurns: Int = 0,
        flipHorizontal: Bool = false,
        lockOriginalAspect: Bool = false
    ) {
        self.aspectRatio = aspectRatio
        self.cropX = max(0.0, min(0.92, cropX))
        self.cropY = max(0.0, min(0.92, cropY))
        self.cropWidth = max(0.08, min(1.0 - self.cropX, cropWidth))
        self.cropHeight = max(0.08, min(1.0 - self.cropY, cropHeight))
        self.straightenDegrees = max(-45.0, min(45.0, straightenDegrees))
        self.quarterTurns = ((quarterTurns % 4) + 4) % 4
        self.flipHorizontal = flipHorizontal
        self.lockOriginalAspect = lockOriginalAspect
    }

    private enum CodingKeys: String, CodingKey {
        case aspectRatio, cropX, cropY, cropWidth, cropHeight
        case straightenDegrees, quarterTurns, flipHorizontal, lockOriginalAspect
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.aspectRatio = try c.decodeIfPresent(PhotoCropAspectRatio.self, forKey: .aspectRatio) ?? .original
        let x = try c.decodeIfPresent(Double.self, forKey: .cropX) ?? 0.0
        let y = try c.decodeIfPresent(Double.self, forKey: .cropY) ?? 0.0
        let w = try c.decodeIfPresent(Double.self, forKey: .cropWidth) ?? 1.0
        let h = try c.decodeIfPresent(Double.self, forKey: .cropHeight) ?? 1.0
        self.cropX = max(0.0, min(0.92, x))
        self.cropY = max(0.0, min(0.92, y))
        self.cropWidth = max(0.08, min(1.0 - self.cropX, w))
        self.cropHeight = max(0.08, min(1.0 - self.cropY, h))
        self.straightenDegrees = max(-45.0, min(45.0, try c.decodeIfPresent(Double.self, forKey: .straightenDegrees) ?? 0.0))
        let turns = try c.decodeIfPresent(Int.self, forKey: .quarterTurns) ?? 0
        self.quarterTurns = ((turns % 4) + 4) % 4
        self.flipHorizontal = try c.decodeIfPresent(Bool.self, forKey: .flipHorizontal) ?? false
        self.lockOriginalAspect = try c.decodeIfPresent(Bool.self, forKey: .lockOriginalAspect) ?? false
    }

    public var normalizedRect: CGRect {
        get { CGRect(x: cropX, y: cropY, width: cropWidth, height: cropHeight) }
        set {
            let x = max(0.0, min(0.92, Double(newValue.origin.x)))
            let y = max(0.0, min(0.92, Double(newValue.origin.y)))
            let w = max(0.08, min(1.0 - x, Double(newValue.size.width)))
            let h = max(0.08, min(1.0 - y, Double(newValue.size.height)))
            cropX = x
            cropY = y
            cropWidth = w
            cropHeight = h
        }
    }

    public var isIdentity: Bool {
        aspectRatio == .original &&
        abs(cropX) < 0.001 &&
        abs(cropY) < 0.001 &&
        abs(cropWidth - 1.0) < 0.001 &&
        abs(cropHeight - 1.0) < 0.001 &&
        abs(straightenDegrees) < 0.05 &&
        (quarterTurns % 4) == 0 &&
        !flipHorizontal
    }

    /// Computes exact centered normalized crop rect for a target `width/height` aspect inside an oriented image of size `(imageWidth, imageHeight)`.
    public static func centeredNormalizedRect(for targetAspect: Double, imageWidth: Double, imageHeight: Double) -> CGRect {
        guard imageWidth > 1, imageHeight > 1, targetAspect > 0.05 else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let imgAspect = imageWidth / imageHeight
        if abs(imgAspect - targetAspect) < 0.002 {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        if imgAspect > targetAspect {
            let w = max(0.1, min(1.0, targetAspect / imgAspect))
            return CGRect(x: (1.0 - w) * 0.5, y: 0.0, width: w, height: 1.0)
        } else {
            let h = max(0.1, min(1.0, imgAspect / targetAspect))
            return CGRect(x: 0.0, y: (1.0 - h) * 0.5, width: 1.0, height: h)
        }
    }

    /// Minimum uniform zoom factor required so a rotated rectangle of dimensions `(width, height)` rotated by `degrees`
    /// completely covers the original unrotated rectangle with zero black corner triangles.
    public static func inscribedScaleFactor(degrees: Double, width: Double, height: Double) -> Double {
        let rad = abs(degrees) * .pi / 180.0
        guard rad > 1e-6, width > 1, height > 1 else { return 1.0 }
        let c = cos(rad)
        let s = sin(rad)
        let scaleW = (width * c + height * s) / width
        let scaleH = (height * c + width * s) / height
        return max(1.0, max(scaleW, scaleH))
    }
}

// MARK: - Pure Interactive Crop Geometry Engine (4 Corners + 4 Edges + Interior Pan + Pinch-Zoom, CI-Testable)
public enum PhotoCropGeometry {
    public enum Handle: Equatable, Sendable {
        case topLeft
        case topRight
        case bottomLeft
        case bottomRight
        case topEdge
        case bottomEdge
        case leftEdge
        case rightEdge
        case interior
    }

    public static let minimumSide: CGFloat = 0.08

    /// Returns exact oriented pixel dimensions after 90-degree clockwise turns.
    public static func orientedDimensions(baseWidth: Double, baseHeight: Double, quarterTurns: Int) -> CGSize {
        let turns = ((quarterTurns % 4) + 4) % 4
        if turns % 2 == 1 {
            return CGSize(width: max(1, baseHeight), height: max(1, baseWidth))
        }
        return CGSize(width: max(1, baseWidth), height: max(1, baseHeight))
    }

    /// Hit-tests all 4 corners (highest priority), 4 edges, and interior move area in fixed viewport coordinates.
    public static func hitTestHandle(
        point: CGPoint,
        boxRect: CGRect,
        isFullFrame: Bool = false,
        cornerHitRadius: CGFloat = 32,
        edgeHitMargin: CGFloat = 24
    ) -> Handle? {
        // Adaptively cap hit radius on tiny boxes so opposite corners never swallow each other
        let adaptiveCornerR = min(cornerHitRadius, max(16, min(boxRect.width, boxRect.height) * 0.42))
        let corners: [(Handle, CGPoint)] = [
            (.topLeft, CGPoint(x: boxRect.minX, y: boxRect.minY)),
            (.topRight, CGPoint(x: boxRect.maxX, y: boxRect.minY)),
            (.bottomLeft, CGPoint(x: boxRect.minX, y: boxRect.maxY)),
            (.bottomRight, CGPoint(x: boxRect.maxX, y: boxRect.maxY))
        ]
        var bestCorner: (Handle, CGFloat)? = nil
        for (h, pt) in corners {
            let d = hypot(point.x - pt.x, point.y - pt.y)
            if d <= adaptiveCornerR {
                if bestCorner == nil || d < bestCorner!.1 {
                    bestCorner = (h, d)
                }
            }
        }
        if let hit = bestCorner {
            return hit.0
        }

        // Check 4 edges (top, bottom, left, right)
        let adaptiveEdgeM = min(edgeHitMargin, max(12, min(boxRect.width, boxRect.height) * 0.30))
        let inHorizSpan = point.x >= boxRect.minX - adaptiveEdgeM && point.x <= boxRect.maxX + adaptiveEdgeM
        let inVertSpan = point.y >= boxRect.minY - adaptiveEdgeM && point.y <= boxRect.maxY + adaptiveEdgeM
        var bestEdge: (Handle, CGFloat)? = nil
        if inHorizSpan {
            let dTop = abs(point.y - boxRect.minY)
            let dBot = abs(point.y - boxRect.maxY)
            if dTop <= adaptiveEdgeM { bestEdge = (.topEdge, dTop) }
            if dBot <= adaptiveEdgeM, bestEdge == nil || dBot < bestEdge!.1 { bestEdge = (.bottomEdge, dBot) }
        }
        if inVertSpan {
            let dLeft = abs(point.x - boxRect.minX)
            let dRight = abs(point.x - boxRect.maxX)
            if dLeft <= adaptiveEdgeM, bestEdge == nil || dLeft < bestEdge!.1 { bestEdge = (.leftEdge, dLeft) }
            if dRight <= adaptiveEdgeM, bestEdge == nil || dRight < bestEdge!.1 { bestEdge = (.rightEdge, dRight) }
        }
        if let edge = bestEdge {
            return edge.0
        }

        // Interior drag moves the crop window freely when smaller than full image
        if boxRect.contains(point) {
            if !isFullFrame {
                return .interior
            }
            // Even when full-frame (0,0,1,1), dragging near any side pulls that edge smoothly instead of dead-stopping
            let dTop = abs(point.y - boxRect.minY)
            let dBot = abs(point.y - boxRect.maxY)
            let dLeft = abs(point.x - boxRect.minX)
            let dRight = abs(point.x - boxRect.maxX)
            let minSideDist = min(min(dTop, dBot), min(dLeft, dRight))
            if minSideDist <= 44 {
                if minSideDist == dTop { return .topEdge }
                if minSideDist == dBot { return .bottomEdge }
                if minSideDist == dLeft { return .leftEdge }
                return .rightEdge
            }
            return .interior
        }
        return nil
    }

    /// Computes updated normalized `[0, 1] x [0, 1]` crop rect for any handle drag (freeform OR locked aspect ratio).
    /// Unlike single-axis naive scaling, locked corners project both `dx` and `dy` onto the aspect ray so
    /// vertical, horizontal, and diagonal drags all shrink/expand smoothly around the anchored opposite corner.
    public static func applyDrag(
        from start: CGRect,
        handle: Handle,
        dx: CGFloat,
        dy: CGFloat,
        lockedAspect: Double?,
        imageAspect: Double
    ) -> CGRect {
        let minS = minimumSide
        let safeImgAspect = max(0.05, imageAspect)

        if handle == .interior {
            let nx = min(max(0.0, 1.0 - start.width), max(0.0, start.origin.x + dx))
            let ny = min(max(0.0, 1.0 - start.height), max(0.0, start.origin.y + dy))
            return CGRect(x: nx, y: ny, width: start.width, height: start.height)
        }

        // Freeform mode: every corner and edge moves independently with zero lock
        guard let targetRatio = lockedAspect, targetRatio > 0.05 else {
            var minX = start.minX
            var maxX = start.maxX
            var minY = start.minY
            var maxY = start.maxY
            switch handle {
            case .topLeft:
                minX = min(maxX - minS, max(0, start.minX + dx))
                minY = min(maxY - minS, max(0, start.minY + dy))
            case .topRight:
                maxX = max(minX + minS, min(1, start.maxX + dx))
                minY = min(maxY - minS, max(0, start.minY + dy))
            case .bottomLeft:
                minX = min(maxX - minS, max(0, start.minX + dx))
                maxY = max(minY + minS, min(1, start.maxY + dy))
            case .bottomRight:
                maxX = max(minX + minS, min(1, start.maxX + dx))
                maxY = max(minY + minS, min(1, start.maxY + dy))
            case .topEdge:
                minY = min(maxY - minS, max(0, start.minY + dy))
            case .bottomEdge:
                maxY = max(minY + minS, min(1, start.maxY + dy))
            case .leftEdge:
                minX = min(maxX - minS, max(0, start.minX + dx))
            case .rightEdge:
                maxX = max(minX + minS, min(1, start.maxX + dx))
            case .interior:
                break
            }
            return CGRect(x: minX, y: minY, width: max(minS, maxX - minX), height: max(minS, maxY - minY))
        }

        // Locked aspect ratio in normalized image coordinates: w / h = targetRatio / imageAspect
        let k = CGFloat(targetRatio / safeImgAspect)
        let minH = max(minS, minS / max(0.05, k))
        let minW = minH * k

        switch handle {
        case .topLeft, .topRight, .bottomLeft, .bottomRight:
            let anchorX: CGFloat = (handle == .topLeft || handle == .bottomLeft) ? start.maxX : start.minX
            let anchorY: CGFloat = (handle == .topLeft || handle == .topRight) ? start.maxY : start.minY
            let maxAvailW: CGFloat = (handle == .topLeft || handle == .bottomLeft) ? anchorX : (1.0 - anchorX)
            let maxAvailH: CGFloat = (handle == .topLeft || handle == .topRight) ? anchorY : (1.0 - anchorY)
            let maxH = min(maxAvailH, maxAvailW / max(0.05, k))

            let candidateW: CGFloat = (handle == .topLeft || handle == .bottomLeft)
                ? (start.width - dx)
                : (start.width + dx)
            let candidateH: CGFloat = (handle == .topLeft || handle == .topRight)
                ? (start.height - dy)
                : (start.height + dy)

            // Orthogonal projection of (candidateW, candidateH) onto locked aspect ray (k * h, h)
            let projectedH = (candidateW * k + candidateH) / (k * k + 1.0)
            let clampedH = min(maxH, max(min(minH, maxH), projectedH))
            let clampedW = clampedH * k

            let nx = (handle == .topLeft || handle == .bottomLeft) ? (anchorX - clampedW) : anchorX
            let ny = (handle == .topLeft || handle == .topRight) ? (anchorY - clampedH) : anchorY
            return CGRect(
                x: max(0, min(1.0 - clampedW, nx)),
                y: max(0, min(1.0 - clampedH, ny)),
                width: clampedW,
                height: clampedH
            )

        case .topEdge, .bottomEdge:
            let anchorY: CGFloat = (handle == .topEdge) ? start.maxY : start.minY
            let maxAvailH: CGFloat = (handle == .topEdge) ? anchorY : (1.0 - anchorY)
            let maxH = min(maxAvailH, 1.0 / max(0.05, k))
            let candidateH: CGFloat = (handle == .topEdge) ? (start.height - dy) : (start.height + dy)
            let clampedH = min(maxH, max(min(minH, maxH), candidateH))
            let clampedW = clampedH * k
            let nx = max(0.0, min(1.0 - clampedW, start.midX - clampedW * 0.5))
            let ny = (handle == .topEdge) ? (anchorY - clampedH) : anchorY
            return CGRect(x: nx, y: max(0.0, min(1.0 - clampedH, ny)), width: clampedW, height: clampedH)

        case .leftEdge, .rightEdge:
            let anchorX: CGFloat = (handle == .leftEdge) ? start.maxX : start.minX
            let maxAvailW: CGFloat = (handle == .leftEdge) ? anchorX : (1.0 - anchorX)
            let maxW = min(maxAvailW, k)
            let candidateW: CGFloat = (handle == .leftEdge) ? (start.width - dx) : (start.width + dx)
            let clampedW = min(maxW, max(min(minW, maxW), candidateW))
            let clampedH = clampedW / max(0.05, k)
            let nx = (handle == .leftEdge) ? (anchorX - clampedW) : anchorX
            let ny = max(0.0, min(1.0 - clampedH, start.midY - clampedH * 0.5))
            return CGRect(x: max(0.0, min(1.0 - clampedW, nx)), y: ny, width: clampedW, height: clampedH)

        case .interior:
            return start
        }
    }

    /// Pinch gesture inside Crop: pinching out (`scale > 1`) zooms in (shrinks crop window around center);
    /// pinching in (`scale < 1`) widens crop window back toward full frame while preserving exact aspect ratio.
    public static func applyPinchScale(from start: CGRect, scale: CGFloat) -> CGRect {
        let clampedScale = max(0.25, min(6.0, scale))
        let factor = 1.0 / clampedScale
        let minFactor = max(minimumSide / max(1e-4, start.width), minimumSide / max(1e-4, start.height))
        let maxFactor = min(1.0 / max(1e-4, start.width), 1.0 / max(1e-4, start.height))
        let safeFactor = min(maxFactor, max(minFactor, factor))
        let newW = start.width * safeFactor
        let newH = start.height * safeFactor
        let nx = max(0.0, min(1.0 - newW, start.midX - newW * 0.5))
        let ny = max(0.0, min(1.0 - newH, start.midY - newH * 0.5))
        return CGRect(x: nx, y: ny, width: newW, height: newH)
    }

    /// Maps a top-left normalized crop rect through a 90-degree clockwise image turn so the same subject stays framed.
    public static func rotateNormalizedRectClockwise90(_ rect: CGRect) -> CGRect {
        let nx = max(0.0, min(1.0 - rect.height, 1.0 - rect.maxY))
        let ny = max(0.0, min(1.0 - rect.width, rect.minX))
        return CGRect(x: nx, y: ny, width: rect.height, height: rect.width)
    }

    /// Maps a top-left normalized crop rect through a horizontal mirror flip so the same subject stays framed.
    public static func flipNormalizedRectHorizontal(_ rect: CGRect) -> CGRect {
        let nx = max(0.0, min(1.0 - rect.width, 1.0 - rect.maxX))
        return CGRect(x: nx, y: rect.minY, width: rect.width, height: rect.height)
    }
}

// MARK: - 8-Band Selective HSL Adjustment State
public enum PhotoHSLColorChannel: Int, CaseIterable, Identifiable, Codable, Sendable {
    case red = 0
    case orange = 1
    case yellow = 2
    case green = 3
    case aqua = 4
    case blue = 5
    case purple = 6
    case magenta = 7

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .red: return "Đỏ"
        case .orange: return "Cam"
        case .yellow: return "Vàng"
        case .green: return "Lục"
        case .aqua: return "Ngọc"
        case .blue: return "Lam"
        case .purple: return "Tím"
        case .magenta: return "Hồng"
        }
    }

    /// Center hue angle in degrees `[0, 360)`.
    public var centerHueDegrees: Double {
        switch self {
        case .red: return 0.0
        case .orange: return 30.0
        case .yellow: return 60.0
        case .green: return 120.0
        case .aqua: return 180.0
        case .blue: return 225.0
        case .purple: return 275.0
        case .magenta: return 325.0
        }
    }

    /// Half-width of smooth cosine falloff window in degrees.
    public var halfWidthDegrees: Double {
        switch self {
        case .red: return 32.0
        case .orange: return 28.0
        case .yellow: return 36.0
        case .green: return 52.0
        case .aqua: return 46.0
        case .blue: return 46.0
        case .purple: return 44.0
        case .magenta: return 38.0
        }
    }

    public var swatchRGB: (Double, Double, Double) {
        switch self {
        case .red: return (0.94, 0.27, 0.25)
        case .orange: return (0.96, 0.56, 0.20)
        case .yellow: return (0.95, 0.83, 0.24)
        case .green: return (0.28, 0.80, 0.42)
        case .aqua: return (0.20, 0.82, 0.84)
        case .blue: return (0.26, 0.55, 0.96)
        case .purple: return (0.62, 0.36, 0.94)
        case .magenta: return (0.92, 0.32, 0.68)
        }
    }
}

public struct PhotoHSLBandValue: Equatable, Hashable, Codable, Sendable {
    /// Hue shift (`-1.0 ... +1.0`, maps to `±30°`).
    public var hue: Double = 0.0
    /// Saturation delta (`-1.0 ... +1.0`).
    public var saturation: Double = 0.0
    /// Luminance delta (`-1.0 ... +1.0`).
    public var luminance: Double = 0.0

    public static let zero = PhotoHSLBandValue()

    public init(hue: Double = 0.0, saturation: Double = 0.0, luminance: Double = 0.0) {
        self.hue = max(-1.0, min(1.0, hue))
        self.saturation = max(-1.0, min(1.0, saturation))
        self.luminance = max(-1.0, min(1.0, luminance))
    }

    public var isIdentity: Bool {
        abs(hue) < 0.005 && abs(saturation) < 0.005 && abs(luminance) < 0.005
    }
}

public struct PhotoHSLState: Equatable, Hashable, Codable, Sendable {
    public var red: PhotoHSLBandValue = .zero
    public var orange: PhotoHSLBandValue = .zero
    public var yellow: PhotoHSLBandValue = .zero
    public var green: PhotoHSLBandValue = .zero
    public var aqua: PhotoHSLBandValue = .zero
    public var blue: PhotoHSLBandValue = .zero
    public var purple: PhotoHSLBandValue = .zero
    public var magenta: PhotoHSLBandValue = .zero

    public static let identity = PhotoHSLState()

    public init(
        red: PhotoHSLBandValue = .zero,
        orange: PhotoHSLBandValue = .zero,
        yellow: PhotoHSLBandValue = .zero,
        green: PhotoHSLBandValue = .zero,
        aqua: PhotoHSLBandValue = .zero,
        blue: PhotoHSLBandValue = .zero,
        purple: PhotoHSLBandValue = .zero,
        magenta: PhotoHSLBandValue = .zero
    ) {
        self.red = red
        self.orange = orange
        self.yellow = yellow
        self.green = green
        self.aqua = aqua
        self.blue = blue
        self.purple = purple
        self.magenta = magenta
    }

    public subscript(channel: PhotoHSLColorChannel) -> PhotoHSLBandValue {
        get {
            switch channel {
            case .red: return red
            case .orange: return orange
            case .yellow: return yellow
            case .green: return green
            case .aqua: return aqua
            case .blue: return blue
            case .purple: return purple
            case .magenta: return magenta
            }
        }
        set {
            switch channel {
            case .red: red = newValue
            case .orange: orange = newValue
            case .yellow: yellow = newValue
            case .green: green = newValue
            case .aqua: aqua = newValue
            case .blue: blue = newValue
            case .purple: purple = newValue
            case .magenta: magenta = newValue
            }
        }
    }

    public var isIdentity: Bool {
        red.isIdentity && orange.isIdentity && yellow.isIdentity && green.isIdentity &&
        aqua.isIdentity && blue.isIdentity && purple.isIdentity && magenta.isIdentity
    }
}

// MARK: - 4-Channel Interactive Tone Curves State (RGB, R, G, B with Monotone Cubic Hermite Spline)
public enum PhotoCurveChannel: String, CaseIterable, Identifiable, Codable, Sendable {
    case rgb = "RGB"
    case red = "Đỏ"
    case green = "Lục"
    case blue = "Lam"

    public var id: String { rawValue }
}

public struct PhotoCurvePoint: Equatable, Hashable, Codable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = max(0.0, min(1.0, x))
        self.y = max(0.0, min(1.0, y))
    }
}

public struct PhotoSingleCurve: Equatable, Hashable, Codable, Sendable {
    /// 5 control points ordered by `x`: black `(0,0)`, shadow `(0.25,0.25)`, midtone `(0.5,0.5)`, highlight `(0.75,0.75)`, white `(1,1)`.
    public var points: [PhotoCurvePoint]

    public static let linear = PhotoSingleCurve(points: [
        PhotoCurvePoint(x: 0.00, y: 0.00),
        PhotoCurvePoint(x: 0.25, y: 0.25),
        PhotoCurvePoint(x: 0.50, y: 0.50),
        PhotoCurvePoint(x: 0.75, y: 0.75),
        PhotoCurvePoint(x: 1.00, y: 1.00)
    ])

    public init(points: [PhotoCurvePoint]) {
        if points.count == 5 {
            self.points = points
        } else {
            self.points = Self.linear.points
        }
    }

    public var isIdentity: Bool {
        guard points.count == 5 else { return true }
        let refs: [Double] = [0.0, 0.25, 0.50, 0.75, 1.0]
        for i in 0..<5 {
            if abs(points[i].x - refs[i]) > 0.004 || abs(points[i].y - refs[i]) > 0.004 {
                return false
            }
        }
        return true
    }

    /// Fritsch–Carlson monotone cubic Hermite interpolation — guarantees smooth, overshoot-free tone curve LUT.
    public func buildLUT(samples: Int = 256) -> [Double] {
        let n = points.count
        guard n >= 2, samples >= 2 else {
            return (0..<max(2, samples)).map { Double($0) / Double(max(1, samples - 1)) }
        }
        var sorted = points.sorted { $0.x < $1.x }
        // Enforce strictly increasing x to prevent division by zero
        for i in 1..<n {
            if sorted[i].x <= sorted[i - 1].x + 0.005 {
                sorted[i].x = min(1.0, sorted[i - 1].x + 0.005)
            }
        }
        var h = [Double](repeating: 0, count: n - 1)
        var delta = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            h[i] = max(1e-5, sorted[i + 1].x - sorted[i].x)
            delta[i] = (sorted[i + 1].y - sorted[i].y) / h[i]
        }
        var m = [Double](repeating: 0, count: n)
        m[0] = delta[0]
        m[n - 1] = delta[n - 2]
        for i in 1..<(n - 1) {
            if delta[i - 1] * delta[i] <= 0.0 {
                m[i] = 0.0
            } else {
                let w1 = 2.0 * h[i] + h[i - 1]
                let w2 = h[i] + 2.0 * h[i - 1]
                m[i] = (w1 + w2) / (w1 / delta[i - 1] + w2 / delta[i])
            }
        }
        // Fritsch–Carlson slope clamping
        for i in 0..<(n - 1) {
            if abs(delta[i]) < 1e-8 {
                m[i] = 0.0
                m[i + 1] = 0.0
            } else {
                let alpha = m[i] / delta[i]
                let beta = m[i + 1] / delta[i]
                let r2 = alpha * alpha + beta * beta
                if r2 > 9.0 {
                    let tau = 3.0 / sqrt(r2)
                    m[i] = tau * alpha * delta[i]
                    m[i + 1] = tau * beta * delta[i]
                }
            }
        }

        var lut = [Double](repeating: 0, count: samples)
        var seg = 0
        for s in 0..<samples {
            let x = Double(s) / Double(samples - 1)
            if x <= sorted[0].x {
                lut[s] = max(0.0, min(1.0, sorted[0].y))
                continue
            }
            if x >= sorted[n - 1].x {
                lut[s] = max(0.0, min(1.0, sorted[n - 1].y))
                continue
            }
            while seg < n - 2 && x > sorted[seg + 1].x {
                seg += 1
            }
            let t = max(0.0, min(1.0, (x - sorted[seg].x) / h[seg]))
            let t2 = t * t
            let t3 = t2 * t
            let h00 = 2.0 * t3 - 3.0 * t2 + 1.0
            let h10 = t3 - 2.0 * t2 + t
            let h01 = -2.0 * t3 + 3.0 * t2
            let h11 = t3 - t2
            let val = h00 * sorted[seg].y + h10 * h[seg] * m[seg] + h01 * sorted[seg + 1].y + h11 * h[seg] * m[seg + 1]
            lut[s] = max(0.0, min(1.0, val))
        }
        return lut
    }
}

public struct PhotoCurvesState: Equatable, Hashable, Codable, Sendable {
    public var rgb: PhotoSingleCurve = .linear
    public var red: PhotoSingleCurve = .linear
    public var green: PhotoSingleCurve = .linear
    public var blue: PhotoSingleCurve = .linear

    public static let identity = PhotoCurvesState()

    public init(
        rgb: PhotoSingleCurve = .linear,
        red: PhotoSingleCurve = .linear,
        green: PhotoSingleCurve = .linear,
        blue: PhotoSingleCurve = .linear
    ) {
        self.rgb = rgb
        self.red = red
        self.green = green
        self.blue = blue
    }

    public subscript(channel: PhotoCurveChannel) -> PhotoSingleCurve {
        get {
            switch channel {
            case .rgb: return rgb
            case .red: return red
            case .green: return green
            case .blue: return blue
            }
        }
        set {
            switch channel {
            case .rgb: rgb = newValue
            case .red: red = newValue
            case .green: green = newValue
            case .blue: blue = newValue
            }
        }
    }

    public var isIdentity: Bool {
        rgb.isIdentity && red.isIdentity && green.isIdentity && blue.isIdentity
    }
}

// MARK: - Complete 14 Effects State
public struct PhotoEffectsState: Equatable, Codable, Sendable {
    public var grain: Double = 0.0              // 0...1
    public var grainSize: Double = 1.25         // 0.6...2.2
    public var vignette: Double = 0.0           // 0...1
    public var vignetteRadius: Double = 1.45    // 0.8...2.2
    public var halation: Double = 0.0           // 0...1
    public var bloom: Double = 0.0              // 0...1
    public var bloomRadius: Double = 12.0       // 4...24
    public var flare: Double = 0.0              // 0...1
    public var flareStyle: PhotoFlareStyle = .topLeftSun
    public var leak: Double = 0.0               // 0...1
    public var leakPattern: Int = 0             // 0...7
    public var burn: Double = 0.0               // 0...1
    public var burnEdge: PhotoBurnEdge = .left
    public var expired: Double = 0.0            // 0...1
    public var fade: Double = 0.0               // 0...1
    public var dust: Double = 0.0               // 0...1
    public var dustSeed: Int = 0                // 0...4
    public var prism: Double = 0.0              // 0...1
    public var prismAxis: PhotoPrismAxis = .horizontal
    public var star: Double = 0.0               // 0...1
    public var starPoints: PhotoStarPoints = .four
    public var dateStamp: PhotoDateStampMode = .off
    public var frameStyle: PhotoFrameStyle = .off
    public var frameLogo: PhotoFrameLogoOption = .alignStudio

    public static let neutral = PhotoEffectsState()

    public init(
        grain: Double = 0.0,
        grainSize: Double = 1.25,
        vignette: Double = 0.0,
        vignetteRadius: Double = 1.45,
        halation: Double = 0.0,
        bloom: Double = 0.0,
        bloomRadius: Double = 12.0,
        flare: Double = 0.0,
        flareStyle: PhotoFlareStyle = .topLeftSun,
        leak: Double = 0.0,
        leakPattern: Int = 0,
        burn: Double = 0.0,
        burnEdge: PhotoBurnEdge = .left,
        expired: Double = 0.0,
        fade: Double = 0.0,
        dust: Double = 0.0,
        dustSeed: Int = 0,
        prism: Double = 0.0,
        prismAxis: PhotoPrismAxis = .horizontal,
        star: Double = 0.0,
        starPoints: PhotoStarPoints = .four,
        dateStamp: PhotoDateStampMode = .off,
        frameStyle: PhotoFrameStyle = .off,
        frameLogo: PhotoFrameLogoOption = .alignStudio
    ) {
        self.grain = grain
        self.grainSize = grainSize
        self.vignette = vignette
        self.vignetteRadius = vignetteRadius
        self.halation = halation
        self.bloom = bloom
        self.bloomRadius = bloomRadius
        self.flare = flare
        self.flareStyle = flareStyle
        self.leak = leak
        self.leakPattern = ((leakPattern % 8) + 8) % 8
        self.burn = burn
        self.burnEdge = burnEdge
        self.expired = expired
        self.fade = fade
        self.dust = dust
        self.dustSeed = ((dustSeed % 5) + 5) % 5
        self.prism = prism
        self.prismAxis = prismAxis
        self.star = star
        self.starPoints = starPoints
        self.dateStamp = dateStamp
        self.frameStyle = frameStyle
        self.frameLogo = frameLogo
    }

    public func isActive(_ kind: PhotoEffectKind) -> Bool {
        switch kind {
        case .grain: return grain >= 0.01
        case .vignette: return vignette >= 0.01
        case .halation: return halation >= 0.01
        case .bloom: return bloom >= 0.01
        case .flare: return flare >= 0.01
        case .leak: return leak >= 0.01
        case .burn: return burn >= 0.01
        case .expired: return expired >= 0.01
        case .fade: return fade >= 0.01
        case .dust: return dust >= 0.01
        case .prism: return prism >= 0.01
        case .star: return star >= 0.01
        case .date: return dateStamp.isEnabled
        case .frame: return frameStyle.isEnabled
        }
    }

    public mutating func reset(_ kind: PhotoEffectKind) {
        switch kind {
        case .grain: grain = 0.0; grainSize = 1.25
        case .vignette: vignette = 0.0; vignetteRadius = 1.45
        case .halation: halation = 0.0
        case .bloom: bloom = 0.0; bloomRadius = 12.0
        case .flare: flare = 0.0
        case .leak: leak = 0.0
        case .burn: burn = 0.0
        case .expired: expired = 0.0
        case .fade: fade = 0.0
        case .dust: dust = 0.0
        case .prism: prism = 0.0
        case .star: star = 0.0
        case .date: dateStamp = .off
        case .frame: frameStyle = .off
        }
    }

    public var isIdentity: Bool {
        !PhotoEffectKind.allCases.contains { isActive($0) }
    }
}

// MARK: - Complete 17 Tools State (Backward-Compatible Codable)
public struct PhotoToolsState: Equatable, Codable, Sendable {
    public var crop: PhotoCropState = .identity
    /// Apple Photos Brilliance (`-1.0 ... +1.0`) — smart dynamic range + shadow/highlight clarity.
    public var brilliance: Double = 0.0
    /// Push / Pull Exposure EV (`-2.0 ... +2.0`).
    public var exposureEV: Double = 0.0
    /// Midtone Brightness (`-1.0 ... +1.0`).
    public var brightness: Double = 0.0
    /// Deep Black Point (`-1.0 ... +1.0`).
    public var blackPoint: Double = 0.0
    /// Specular Whites (`-1.0 ... +1.0`).
    public var whites: Double = 0.0
    /// Warmth (`-1.0 ... +1.0`).
    public var warmth: Double = 0.0
    /// Tint (`-1.0 ... +1.0`).
    public var tint: Double = 0.0
    /// Contrast (`-1.0 ... +1.0`).
    public var contrast: Double = 0.0
    /// Highlights (`-1.0 ... +1.0`).
    public var highlights: Double = 0.0
    /// Shadows (`-1.0 ... +1.0`).
    public var shadows: Double = 0.0
    /// Saturation (`-1.0 ... +1.0`).
    public var saturation: Double = 0.0
    /// Vibrance (`-1.0 ... +1.0`).
    public var vibrance: Double = 0.0
    /// 8-Band Selective HSL.
    public var hsl: PhotoHSLState = .identity
    /// 4-Channel Interactive Tone Curves.
    public var curves: PhotoCurvesState = .identity
    /// Sharpness (`0.0 ... 1.0`).
    public var sharpness: Double = 0.0
    /// Micro-contrast / Clarity (`0.0 ... 1.0`).
    public var clarity: Double = 0.0
    /// Luminance / Chroma Noise Reduction (`0.0 ... 1.0`).
    public var noiseReduction: Double = 0.0

    public static let neutral = PhotoToolsState()

    public init(
        crop: PhotoCropState = .identity,
        brilliance: Double = 0.0,
        exposureEV: Double = 0.0,
        brightness: Double = 0.0,
        blackPoint: Double = 0.0,
        whites: Double = 0.0,
        warmth: Double = 0.0,
        tint: Double = 0.0,
        contrast: Double = 0.0,
        highlights: Double = 0.0,
        shadows: Double = 0.0,
        saturation: Double = 0.0,
        vibrance: Double = 0.0,
        hsl: PhotoHSLState = .identity,
        curves: PhotoCurvesState = .identity,
        sharpness: Double = 0.0,
        clarity: Double = 0.0,
        noiseReduction: Double = 0.0
    ) {
        self.crop = crop
        self.brilliance = brilliance
        self.exposureEV = exposureEV
        self.brightness = brightness
        self.blackPoint = blackPoint
        self.whites = whites
        self.warmth = warmth
        self.tint = tint
        self.contrast = contrast
        self.highlights = highlights
        self.shadows = shadows
        self.saturation = saturation
        self.vibrance = vibrance
        self.hsl = hsl
        self.curves = curves
        self.sharpness = sharpness
        self.clarity = clarity
        self.noiseReduction = noiseReduction
    }

    private enum CodingKeys: String, CodingKey {
        case crop, brilliance, exposureEV, brightness, blackPoint, whites
        case warmth, tint, contrast, highlights, shadows, saturation, vibrance
        case hsl, curves, sharpness, clarity, noiseReduction
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.crop = try c.decodeIfPresent(PhotoCropState.self, forKey: .crop) ?? .identity
        self.brilliance = try c.decodeIfPresent(Double.self, forKey: .brilliance) ?? 0.0
        self.exposureEV = try c.decodeIfPresent(Double.self, forKey: .exposureEV) ?? 0.0
        self.brightness = try c.decodeIfPresent(Double.self, forKey: .brightness) ?? 0.0
        self.blackPoint = try c.decodeIfPresent(Double.self, forKey: .blackPoint) ?? 0.0
        self.whites = try c.decodeIfPresent(Double.self, forKey: .whites) ?? 0.0
        self.warmth = try c.decodeIfPresent(Double.self, forKey: .warmth) ?? 0.0
        self.tint = try c.decodeIfPresent(Double.self, forKey: .tint) ?? 0.0
        self.contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? 0.0
        self.highlights = try c.decodeIfPresent(Double.self, forKey: .highlights) ?? 0.0
        self.shadows = try c.decodeIfPresent(Double.self, forKey: .shadows) ?? 0.0
        self.saturation = try c.decodeIfPresent(Double.self, forKey: .saturation) ?? 0.0
        self.vibrance = try c.decodeIfPresent(Double.self, forKey: .vibrance) ?? 0.0
        self.hsl = try c.decodeIfPresent(PhotoHSLState.self, forKey: .hsl) ?? .identity
        self.curves = try c.decodeIfPresent(PhotoCurvesState.self, forKey: .curves) ?? .identity
        self.sharpness = try c.decodeIfPresent(Double.self, forKey: .sharpness) ?? 0.0
        self.clarity = try c.decodeIfPresent(Double.self, forKey: .clarity) ?? 0.0
        self.noiseReduction = try c.decodeIfPresent(Double.self, forKey: .noiseReduction) ?? 0.0
    }

    /// Normalized signed progress `(-1 ... +1)` for real-iPhone Apple Photos circular ring badges.
    public func normalizedDialProgress(for kind: PhotoToolKind) -> Double {
        switch kind {
        case .crop: return crop.isIdentity ? 0.0 : 1.0
        case .brilliance: return max(-1.0, min(1.0, brilliance))
        case .exposure: return max(-1.0, min(1.0, exposureEV / 2.0))
        case .brightness: return max(-1.0, min(1.0, brightness))
        case .blackPoint: return max(-1.0, min(1.0, blackPoint))
        case .whites: return max(-1.0, min(1.0, whites))
        case .warmth: return max(-1.0, min(1.0, warmth))
        case .tint: return max(-1.0, min(1.0, tint))
        case .contrast: return max(-1.0, min(1.0, contrast))
        case .highlights: return max(-1.0, min(1.0, highlights))
        case .shadows: return max(-1.0, min(1.0, shadows))
        case .saturation: return max(-1.0, min(1.0, saturation))
        case .vibrance: return max(-1.0, min(1.0, vibrance))
        case .hsl: return hsl.isIdentity ? 0.0 : 1.0
        case .curves: return curves.isIdentity ? 0.0 : 1.0
        case .detail: return max(0.0, min(1.0, max(sharpness, clarity)))
        case .noiseReduction: return max(0.0, min(1.0, noiseReduction))
        }
    }

    public func isActive(_ kind: PhotoToolKind) -> Bool {
        switch kind {
        case .crop: return !crop.isIdentity
        case .brilliance: return abs(brilliance) >= 0.01
        case .exposure: return abs(exposureEV) >= 0.02
        case .brightness: return abs(brightness) >= 0.01
        case .blackPoint: return abs(blackPoint) >= 0.01
        case .whites: return abs(whites) >= 0.01
        case .warmth: return abs(warmth) >= 0.01
        case .tint: return abs(tint) >= 0.01
        case .contrast: return abs(contrast) >= 0.01
        case .highlights: return abs(highlights) >= 0.01
        case .shadows: return abs(shadows) >= 0.01
        case .saturation: return abs(saturation) >= 0.01
        case .vibrance: return abs(vibrance) >= 0.01
        case .hsl: return !hsl.isIdentity
        case .curves: return !curves.isIdentity
        case .detail: return sharpness >= 0.01 || clarity >= 0.01
        case .noiseReduction: return noiseReduction >= 0.01
        }
    }

    public mutating func reset(_ kind: PhotoToolKind) {
        switch kind {
        case .crop: crop = .identity
        case .brilliance: brilliance = 0.0
        case .exposure: exposureEV = 0.0
        case .brightness: brightness = 0.0
        case .blackPoint: blackPoint = 0.0
        case .whites: whites = 0.0
        case .warmth: warmth = 0.0
        case .tint: tint = 0.0
        case .contrast: contrast = 0.0
        case .highlights: highlights = 0.0
        case .shadows: shadows = 0.0
        case .saturation: saturation = 0.0
        case .vibrance: vibrance = 0.0
        case .hsl: hsl = .identity
        case .curves: curves = .identity
        case .detail: sharpness = 0.0; clarity = 0.0
        case .noiseReduction: noiseReduction = 0.0
        }
    }

    public var isIdentity: Bool {
        !PhotoToolKind.allCases.contains { isActive($0) }
    }

    /// Returns a copy with Crop stripped (for saving reusable Recipes across different photos).
    public var withoutCrop: PhotoToolsState {
        var copy = self
        copy.crop = .identity
        return copy
    }
}

// MARK: - Complete Unified Non-Destructive Edit State
public struct PhotoDarkroomEditState: Equatable, Codable, Sendable {
    /// Matches `FilmPreset.rawValue` (e.g. `"Original Clean"`, `"Kodak Gold 200"`).
    public var presetRawValue: String
    /// Film preset blend intensity (`0.0 ... 1.0`).
    public var filmIntensity: Double
    /// Optional active Recipe ID (built-in or user custom).
    public var activeRecipeID: String?
    /// Optional active Recipe display name.
    public var activeRecipeName: String?
    /// Toggle for Neural Image-Adaptive 3D-LUT + Pixel-Aware AI Color Enhancement.
    public var isAIEnhanced: Bool
    /// Smooth user-tunable intensity (`0.0 ... 1.0`) for AI Color Enhancement.
    public var aiEnhanceIntensity: Double
    /// All 14 optical & analog effects.
    public var effects: PhotoEffectsState
    /// All 17 tone, color, geometry, HSL, Curves, detail & denoise tools.
    public var tools: PhotoToolsState

    public init(
        presetRawValue: String = "Original Clean",
        filmIntensity: Double = 1.0,
        activeRecipeID: String? = nil,
        activeRecipeName: String? = nil,
        isAIEnhanced: Bool = false,
        aiEnhanceIntensity: Double = 0.85,
        effects: PhotoEffectsState = .neutral,
        tools: PhotoToolsState = .neutral
    ) {
        self.presetRawValue = presetRawValue
        self.filmIntensity = max(0.0, min(1.0, filmIntensity))
        self.activeRecipeID = activeRecipeID
        self.activeRecipeName = activeRecipeName
        self.isAIEnhanced = isAIEnhanced
        self.aiEnhanceIntensity = max(0.0, min(1.0, aiEnhanceIntensity))
        self.effects = effects
        self.tools = tools
    }

    private enum CodingKeys: String, CodingKey {
        case presetRawValue, filmIntensity, activeRecipeID, activeRecipeName
        case isAIEnhanced, aiEnhanceIntensity, effects, tools
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.presetRawValue = try c.decodeIfPresent(String.self, forKey: .presetRawValue) ?? "Original Clean"
        self.filmIntensity = max(0.0, min(1.0, try c.decodeIfPresent(Double.self, forKey: .filmIntensity) ?? 1.0))
        self.activeRecipeID = try c.decodeIfPresent(String.self, forKey: .activeRecipeID)
        self.activeRecipeName = try c.decodeIfPresent(String.self, forKey: .activeRecipeName)
        self.isAIEnhanced = try c.decodeIfPresent(Bool.self, forKey: .isAIEnhanced) ?? false
        self.aiEnhanceIntensity = max(0.0, min(1.0, try c.decodeIfPresent(Double.self, forKey: .aiEnhanceIntensity) ?? 0.85))
        self.effects = try c.decodeIfPresent(PhotoEffectsState.self, forKey: .effects) ?? .neutral
        self.tools = try c.decodeIfPresent(PhotoToolsState.self, forKey: .tools) ?? .neutral
    }

    public func isModifiedComparedTo(initialPresetRaw: String) -> Bool {
        presetRawValue != initialPresetRaw ||
        abs(filmIntensity - 1.0) > 0.015 ||
        (isAIEnhanced && aiEnhanceIntensity > 0.01) ||
        !effects.isIdentity ||
        !tools.isIdentity
    }

    public var hasVisualColorOrEffectOrGeometryWork: Bool {
        let hasFilm = presetRawValue != "Original Clean" && presetRawValue != "AI Full Auto Color" && presetRawValue != "Pro Color" && filmIntensity > 0.005
        return hasFilm || (isAIEnhanced && aiEnhanceIntensity > 0.01) || !effects.isIdentity || !tools.isIdentity
    }
}

// MARK: - Bounded Undo / Redo History Stack
public struct PhotoDarkroomHistoryStack: Sendable {
    private var undoStack: [PhotoDarkroomEditState] = []
    private var redoStack: [PhotoDarkroomEditState] = []
    public let maxDepth: Int

    public init(maxDepth: Int = 40) {
        self.maxDepth = max(4, maxDepth)
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var undoCount: Int { undoStack.count }
    public var redoCount: Int { redoStack.count }

    /// Records the state *before* applying a committed change.
    public mutating func pushUndoSnapshot(_ previousState: PhotoDarkroomEditState, newState: PhotoDarkroomEditState) {
        guard previousState != newState else { return }
        if undoStack.last == previousState { return }
        undoStack.append(previousState)
        if undoStack.count > maxDepth {
            undoStack.removeFirst(undoStack.count - maxDepth)
        }
        redoStack.removeAll()
    }

    public mutating func undo(current: PhotoDarkroomEditState) -> PhotoDarkroomEditState? {
        guard let previous = undoStack.popLast() else { return nil }
        redoStack.append(current)
        return previous
    }

    public mutating func redo(current: PhotoDarkroomEditState) -> PhotoDarkroomEditState? {
        guard let next = redoStack.popLast() else { return nil }
        undoStack.append(current)
        return next
    }

    public mutating func clear() {
        undoStack.removeAll()
        redoStack.removeAll()
    }
}

// MARK: - Darkroom Recipe (Film + Effects + Tools Bundle)
public struct PhotoDarkroomRecipe: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public var name: String
    public let isBuiltIn: Bool
    public var presetRawValue: String
    public var filmIntensity: Double
    public var effects: PhotoEffectsState
    public var tools: PhotoToolsState

    public init(
        id: String,
        name: String,
        isBuiltIn: Bool,
        presetRawValue: String,
        filmIntensity: Double = 1.0,
        effects: PhotoEffectsState = .neutral,
        tools: PhotoToolsState = .neutral
    ) {
        self.id = id
        self.name = name
        self.isBuiltIn = isBuiltIn
        self.presetRawValue = presetRawValue
        self.filmIntensity = max(0.0, min(1.0, filmIntensity))
        self.effects = effects
        self.tools = tools.withoutCrop
    }

    public func apply(preservingCropFrom current: PhotoDarkroomEditState) -> PhotoDarkroomEditState {
        var appliedTools = tools.withoutCrop
        appliedTools.crop = current.tools.crop
        return PhotoDarkroomEditState(
            presetRawValue: presetRawValue,
            filmIntensity: filmIntensity,
            activeRecipeID: id,
            activeRecipeName: name,
            isAIEnhanced: false,
            effects: effects,
            tools: appliedTools
        )
    }

    // 23 Curated Built-in Analog Editorial Recipes (Distinct Film + Effects + Tools Signatures)
    public static let builtInRecipes: [PhotoDarkroomRecipe] = [
        PhotoDarkroomRecipe(
            id: "recipe.sun_deck",
            name: "SUN DECK",
            isBuiltIn: true,
            presetRawValue: "Kodak Gold 200",
            filmIntensity: 0.92,
            effects: PhotoEffectsState(grain: 0.24, bloom: 0.24, fade: 0.10),
            tools: PhotoToolsState(exposureEV: 0.14, warmth: 0.22, highlights: -0.18, shadows: 0.14, vibrance: 0.15)
        ),
        PhotoDarkroomRecipe(
            id: "recipe.coast_road",
            name: "COAST ROAD",
            isBuiltIn: true,
            presetRawValue: "Fuji Pro 400H",
            filmIntensity: 0.95,
            effects: PhotoEffectsState(grain: 0.22, vignette: 0.12, fade: 0.16),
            tools: PhotoToolsState(exposureEV: 0.10, warmth: -0.12, tint: -0.06, highlights: -0.14, shadows: 0.18,
                                   hsl: PhotoHSLState(aqua: PhotoHSLBandValue(hue: -0.10, saturation: 0.18, luminance: 0.08),
                                                      blue: PhotoHSLBandValue(hue: -0.08, saturation: 0.12, luminance: 0.06)))
        ),
        PhotoDarkroomRecipe(
            id: "recipe.moody",
            name: "MOODY",
            isBuiltIn: true,
            presetRawValue: "Classic Chrome",
            filmIntensity: 1.0,
            effects: PhotoEffectsState(grain: 0.34, vignette: 0.36, fade: 0.14),
            tools: PhotoToolsState(exposureEV: -0.22, warmth: -0.08, contrast: 0.22, highlights: -0.24, shadows: -0.18, saturation: -0.22, clarity: 0.24)
        ),
        PhotoDarkroomRecipe(
            id: "recipe.moss",
            name: "MOSS",
            isBuiltIn: true,
            presetRawValue: "Classic Neg",
            filmIntensity: 0.92,
            effects: PhotoEffectsState(grain: 0.28, halation: 0.18, fade: 0.18),
            tools: PhotoToolsState(exposureEV: -0.08, warmth: 0.06, tint: -0.16, contrast: 0.12, shadows: 0.10,
                                   hsl: PhotoHSLState(green: PhotoHSLBandValue(hue: -0.18, saturation: -0.16, luminance: -0.18)))
        ),
        PhotoDarkroomRecipe(
            id: "recipe.cozy",
            name: "COZY",
            isBuiltIn: true,
            presetRawValue: "CPM35",
            filmIntensity: 0.90,
            effects: PhotoEffectsState(grain: 0.22, vignette: 0.16, bloom: 0.26, fade: 0.12),
            tools: PhotoToolsState(warmth: 0.26, tint: 0.06, contrast: -0.06, shadows: 0.16, vibrance: 0.10)
        ),
        PhotoDarkroomRecipe(
            id: "recipe.lagoon",
            name: "LAGOON",
            isBuiltIn: true,
            presetRawValue: "Astia 100F",
            filmIntensity: 0.90,
            effects: PhotoEffectsState(grain: 0.16, bloom: 0.16),
            tools: PhotoToolsState(warmth: -0.16, tint: -0.08, highlights: -0.12, vibrance: 0.22,
                                   hsl: PhotoHSLState(aqua: PhotoHSLBandValue(hue: -0.12, saturation: 0.26, luminance: 0.08),
                                                      blue: PhotoHSLBandValue(hue: -0.14, saturation: 0.20, luminance: -0.06)))
        ),
        PhotoDarkroomRecipe(
            id: "recipe.market_noon",
            name: "MARKET NOON",
            isBuiltIn: true,
            presetRawValue: "Kodak Ektar 100",
            filmIntensity: 0.90,
            effects: PhotoEffectsState(grain: 0.20, flare: 0.22, flareStyle: .topRightSun),
            tools: PhotoToolsState(exposureEV: 0.12, warmth: 0.18, contrast: 0.16, highlights: -0.22, vibrance: 0.20, clarity: 0.22)
        ),
        PhotoDarkroomRecipe(
            id: "recipe.indigo",
            name: "INDIGO",
            isBuiltIn: true,
            presetRawValue: "CineStill 800T",
            filmIntensity: 0.92,
            effects: PhotoEffectsState(grain: 0.30, vignette: 0.24, halation: 0.32),
            tools: PhotoToolsState(exposureEV: -0.12, warmth: -0.28, tint: 0.10, contrast: 0.16, shadows: -0.10,
                                   hsl: PhotoHSLState(blue: PhotoHSLBandValue(hue: 0.14, saturation: 0.22, luminance: -0.12)))
        ),
        PhotoDarkroomRecipe(
            id: "recipe.pop",
            name: "POP",
            isBuiltIn: true,
            presetRawValue: "Fuji Velvia 50",
            filmIntensity: 0.88,
            effects: PhotoEffectsState(grain: 0.14),
            tools: PhotoToolsState(contrast: 0.22, highlights: -0.10, saturation: 0.16, vibrance: 0.28, sharpness: 0.32, clarity: 0.26)
        ),
        PhotoDarkroomRecipe(
            id: "recipe.autumn_lane",
            name: "AUTUMN LANE",
            isBuiltIn: true,
            presetRawValue: "Kodak Portra 400",
            filmIntensity: 0.95,
            effects: PhotoEffectsState(grain: 0.24, vignette: 0.18, leak: 0.22, leakPattern: 1, fade: 0.12),
            tools: PhotoToolsState(warmth: 0.28, contrast: 0.08,
                                   hsl: PhotoHSLState(orange: PhotoHSLBandValue(hue: -0.10, saturation: 0.24, luminance: 0.04),
                                                      yellow: PhotoHSLBandValue(hue: -0.28, saturation: 0.18, luminance: -0.06),
                                                      green: PhotoHSLBandValue(hue: -0.35, saturation: -0.22, luminance: -0.12)))
        ),
        PhotoDarkroomRecipe(
            id: "recipe.platform_wait",
            name: "PLATFORM WAIT",
            isBuiltIn: true,
            presetRawValue: "GR3 Positive",
            filmIntensity: 0.92,
            effects: PhotoEffectsState(grain: 0.32, vignette: 0.28, fade: 0.10),
            tools: PhotoToolsState(warmth: -0.10, contrast: 0.20, highlights: -0.18, shadows: -0.12, saturation: -0.16, clarity: 0.28)
        ),
        PhotoDarkroomRecipe(
            id: "recipe.rooftop_dusk",
            name: "ROOFTOP DUSK",
            isBuiltIn: true,
            presetRawValue: "Sunset Glow",
            filmIntensity: 0.86,
            effects: PhotoEffectsState(grain: 0.26, halation: 0.36, bloom: 0.28, fade: 0.12),
            tools: PhotoToolsState(warmth: 0.20, tint: 0.18, highlights: -0.20, shadows: 0.12, vibrance: 0.18)
        ),
        PhotoDarkroomRecipe(
            id: "recipe.lake_holiday",
            name: "LAKE HOLIDAY",
            isBuiltIn: true,
            presetRawValue: "Kodak ColorPlus",
            filmIntensity: 0.92,
            effects: PhotoEffectsState(grain: 0.20, bloom: 0.18, fade: 0.14, dateStamp: .classicQuartz),
            tools: PhotoToolsState(exposureEV: 0.16, warmth: 0.16, shadows: 0.20, vibrance: 0.14)
        ),
        PhotoDarkroomRecipe(
            id: "recipe.nostalgic",
            name: "NOSTALGIC",
            isBuiltIn: true,
            presetRawValue: "1998",
            filmIntensity: 0.88,
            effects: PhotoEffectsState(grain: 0.36, vignette: 0.22, expired: 0.38, fade: 0.24, dust: 0.26, dustSeed: 1),
            tools: PhotoToolsState(warmth: 0.14, contrast: -0.08, saturation: -0.12)
        ),
        PhotoDarkroomRecipe(
            id: "recipe.violet_ridge",
            name: "VIOLET RIDGE",
            isBuiltIn: true,
            presetRawValue: "Toy K",
            filmIntensity: 0.85,
            effects: PhotoEffectsState(grain: 0.24, bloom: 0.22, fade: 0.20, prism: 0.22, prismAxis: .diagonal),
            tools: PhotoToolsState(warmth: -0.14, tint: 0.26, shadows: 0.12,
                                   hsl: PhotoHSLState(purple: PhotoHSLBandValue(hue: 0.06, saturation: 0.24, luminance: 0.04)))
        ),
        PhotoDarkroomRecipe(
            id: "recipe.fern_trail",
            name: "FERN TRAIL",
            isBuiltIn: true,
            presetRawValue: "FUJI X",
            filmIntensity: 0.92,
            effects: PhotoEffectsState(grain: 0.24, vignette: 0.24, fade: 0.08),
            tools: PhotoToolsState(exposureEV: -0.06, tint: -0.12, contrast: 0.14, highlights: -0.18,
                                   hsl: PhotoHSLState(green: PhotoHSLBandValue(hue: 0.10, saturation: 0.12, luminance: -0.16)),
                                   clarity: 0.22)
        ),
        PhotoDarkroomRecipe(
            id: "recipe.concrete_steps",
            name: "CONCRETE STEPS",
            isBuiltIn: true,
            presetRawValue: "Neopan Acros",
            filmIntensity: 1.0,
            effects: PhotoEffectsState(grain: 0.42, grainSize: 1.45, vignette: 0.26, fade: 0.08),
            tools: PhotoToolsState(contrast: 0.26, highlights: -0.12, shadows: -0.14, sharpness: 0.35, clarity: 0.36)
        ),
        PhotoDarkroomRecipe(
            id: "recipe.last_tram",
            name: "LAST TRAM",
            isBuiltIn: true,
            presetRawValue: "CineStill 800T",
            filmIntensity: 1.0,
            effects: PhotoEffectsState(grain: 0.36, vignette: 0.30, halation: 0.52, bloom: 0.22, star: 0.34, starPoints: .four),
            tools: PhotoToolsState(exposureEV: -0.10, warmth: -0.20, contrast: 0.22, highlights: -0.14)
        ),
        PhotoDarkroomRecipe(
            id: "recipe.wet_pavement",
            name: "WET PAVEMENT",
            isBuiltIn: true,
            presetRawValue: "GR High-B&W",
            filmIntensity: 0.96,
            effects: PhotoEffectsState(grain: 0.38, vignette: 0.38),
            tools: PhotoToolsState(exposureEV: -0.16, contrast: 0.34, shadows: -0.22, sharpness: 0.40, clarity: 0.42)
        ),
        PhotoDarkroomRecipe(
            id: "recipe.window_seat",
            name: "WINDOW SEAT",
            isBuiltIn: true,
            presetRawValue: "FXN 35",
            filmIntensity: 0.90,
            effects: PhotoEffectsState(grain: 0.22, bloom: 0.30, fade: 0.18),
            tools: PhotoToolsState(exposureEV: 0.08, warmth: 0.12, contrast: -0.06, highlights: -0.20, shadows: 0.22)
        ),
        PhotoDarkroomRecipe(
            id: "recipe.arcade_lights",
            name: "ARCADE LIGHTS",
            isBuiltIn: true,
            presetRawValue: "CCD1",
            filmIntensity: 0.90,
            effects: PhotoEffectsState(grain: 0.24, halation: 0.44, bloom: 0.30, star: 0.42, starPoints: .six),
            tools: PhotoToolsState(contrast: 0.18, saturation: 0.20, vibrance: 0.24)
        ),
        PhotoDarkroomRecipe(
            id: "recipe.cinematic",
            name: "CINEMATIC",
            isBuiltIn: true,
            presetRawValue: "Kodak 500D",
            filmIntensity: 0.95,
            effects: PhotoEffectsState(grain: 0.28, vignette: 0.26, halation: 0.28, fade: 0.10),
            tools: PhotoToolsState(contrast: 0.18, highlights: -0.18, shadows: -0.08,
                                   hsl: PhotoHSLState(orange: PhotoHSLBandValue(hue: -0.06, saturation: 0.16, luminance: 0.04),
                                                      aqua: PhotoHSLBandValue(hue: 0.08, saturation: 0.18, luminance: -0.06),
                                                      blue: PhotoHSLBandValue(hue: -0.14, saturation: 0.14, luminance: -0.10)))
        ),
        PhotoDarkroomRecipe(
            id: "recipe.blush",
            name: "BLUSH",
            isBuiltIn: true,
            presetRawValue: "Kodak Portra 400",
            filmIntensity: 0.88,
            effects: PhotoEffectsState(grain: 0.18, bloom: 0.32, fade: 0.22),
            tools: PhotoToolsState(exposureEV: 0.14, warmth: 0.12, tint: 0.22, contrast: -0.10, shadows: 0.20, saturation: -0.08)
        )
    ]
}

// MARK: - Persistent Store for User Recipes ("MINE") & Favorites ("FAVORITES")
public final class PhotoDarkroomRecipeStore: @unchecked Sendable {
    public static let shared = PhotoDarkroomRecipeStore()

    private let lock = NSLock()
    private let defaults: UserDefaults
    private let customRecipesKey: String
    private let favoriteFilmsKey: String
    private let favoriteRecipesKey: String

    public init(
        defaults: UserDefaults = .standard,
        keyPrefix: String = "alignai.darkroom.v1"
    ) {
        self.defaults = defaults
        self.customRecipesKey = "\(keyPrefix).customRecipes"
        self.favoriteFilmsKey = "\(keyPrefix).favoriteFilms"
        self.favoriteRecipesKey = "\(keyPrefix).favoriteRecipes"
    }

    public func loadCustomRecipes() -> [PhotoDarkroomRecipe] {
        lock.lock()
        defer { lock.unlock() }
        guard let data = defaults.data(forKey: customRecipesKey),
              let decoded = try? JSONDecoder().decode([PhotoDarkroomRecipe].self, from: data) else {
            return []
        }
        return decoded
    }

    public func saveCustomRecipe(_ recipe: PhotoDarkroomRecipe) -> [PhotoDarkroomRecipe] {
        lock.lock()
        defer { lock.unlock() }
        var current = loadCustomRecipesUnlocked()
        if let idx = current.firstIndex(where: { $0.id == recipe.id }) {
            current[idx] = recipe
        } else {
            current.insert(recipe, at: 0)
        }
        persistCustomRecipesUnlocked(current)
        return current
    }

    public func deleteCustomRecipe(id: String) -> [PhotoDarkroomRecipe] {
        lock.lock()
        defer { lock.unlock() }
        var current = loadCustomRecipesUnlocked()
        current.removeAll { $0.id == id }
        persistCustomRecipesUnlocked(current)
        var favs = loadSetUnlocked(forKey: favoriteRecipesKey)
        favs.remove(id)
        saveSetUnlocked(favs, forKey: favoriteRecipesKey)
        return current
    }

    public func loadFavoriteFilmRawValues() -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return loadSetUnlocked(forKey: favoriteFilmsKey)
    }

    public func toggleFavoriteFilm(_ presetRawValue: String) -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        var set = loadSetUnlocked(forKey: favoriteFilmsKey)
        if set.contains(presetRawValue) {
            set.remove(presetRawValue)
        } else {
            set.insert(presetRawValue)
        }
        saveSetUnlocked(set, forKey: favoriteFilmsKey)
        return set
    }

    public func loadFavoriteRecipeIDs() -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return loadSetUnlocked(forKey: favoriteRecipesKey)
    }

    public func toggleFavoriteRecipe(_ recipeID: String) -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        var set = loadSetUnlocked(forKey: favoriteRecipesKey)
        if set.contains(recipeID) {
            set.remove(recipeID)
        } else {
            set.insert(recipeID)
        }
        saveSetUnlocked(set, forKey: favoriteRecipesKey)
        return set
    }

    private func loadCustomRecipesUnlocked() -> [PhotoDarkroomRecipe] {
        guard let data = defaults.data(forKey: customRecipesKey),
              let decoded = try? JSONDecoder().decode([PhotoDarkroomRecipe].self, from: data) else {
            return []
        }
        return decoded
    }

    private func persistCustomRecipesUnlocked(_ recipes: [PhotoDarkroomRecipe]) {
        if let encoded = try? JSONEncoder().encode(recipes) {
            defaults.set(encoded, forKey: customRecipesKey)
        }
    }

    private func loadSetUnlocked(forKey key: String) -> Set<String> {
        Set(defaults.stringArray(forKey: key) ?? [])
    }

    private func saveSetUnlocked(_ set: Set<String>, forKey key: String) {
        defaults.set(Array(set).sorted(), forKey: key)
    }
}

// MARK: - Pure Video Preview Metadata & Synchronized Aspect Geometry
public struct VideoPreviewMetadata: Equatable, Sendable {
    public let displaySize: CGSize
    public let durationSeconds: Double
    public let nominalFPS: Double
    public let codecLabel: String
    public let fileSizeBytes: Int64

    public init(
        displaySize: CGSize,
        durationSeconds: Double,
        nominalFPS: Double,
        codecLabel: String,
        fileSizeBytes: Int64
    ) {
        self.displaySize = displaySize
        self.durationSeconds = durationSeconds
        self.nominalFPS = nominalFPS
        self.codecLabel = codecLabel
        self.fileSizeBytes = fileSizeBytes
    }

    public static let placeholder = VideoPreviewMetadata(
        displaySize: CGSize(width: 1080, height: 1920),
        durationSeconds: 0,
        nominalFPS: 0,
        codecLabel: "VIDEO",
        fileSizeBytes: 0
    )

    public var aspectRatio: CGFloat {
        guard displaySize.width > 1, displaySize.height > 1 else { return 9.0 / 16.0 }
        return displaySize.width / displaySize.height
    }

    public var resolutionTierLabel: String {
        let w = displaySize.width.isFinite ? Int(round(max(0, min(100_000, displaySize.width)))) : 0
        let h = displaySize.height.isFinite ? Int(round(max(0, min(100_000, displaySize.height)))) : 0
        return Self.resolutionTierLabel(width: w, height: h)
    }

    public var headerPrimaryLine: String {
        let fpsText = (nominalFPS.isFinite && nominalFPS >= 1.0)
            ? "\(Int(round(min(1000.0, nominalFPS))))fps"
            : nil
        if let fpsText {
            return "\(resolutionTierLabel) · \(fpsText)"
        }
        return resolutionTierLabel
    }

    public var headerSecondaryLine: String {
        var parts: [String] = []
        if durationSeconds > 0.01 {
            parts.append(Self.formatDuration(durationSeconds))
        }
        if fileSizeBytes > 0 {
            parts.append(Self.formatFileSize(fileSizeBytes))
        }
        parts.append(codecLabel)
        return parts.joined(separator: " · ")
    }

    public var aspectRatioLabel: String {
        Self.aspectLabel(for: displaySize)
    }

    public static func orientedSize(naturalSize: CGSize, preferredTransform: CGAffineTransform) -> CGSize {
        let transformed = naturalSize.applying(preferredTransform)
        let w = abs(transformed.width)
        let h = abs(transformed.height)
        guard w.isFinite, h.isFinite, w > 1, h > 1 else {
            return CGSize(width: 1080, height: 1920)
        }
        return CGSize(width: w, height: h)
    }

    public static func fittedViewportSize(videoSize: CGSize, in containerSize: CGSize) -> CGSize {
        let maxW = max(1, containerSize.width)
        let maxH = max(1, containerSize.height)
        let aspect: CGFloat = (videoSize.width > 1 && videoSize.height > 1)
            ? (videoSize.width / videoSize.height)
            : (9.0 / 16.0)
        let containerAspect = maxW / maxH
        if aspect > containerAspect {
            let w = maxW
            return CGSize(width: w, height: max(1, w / aspect))
        } else {
            let h = maxH
            return CGSize(width: max(1, h * aspect), height: h)
        }
    }

    public static func resolutionTierLabel(width: Int, height: Int) -> String {
        let longSide = max(width, height)
        let shortSide = min(width, height)
        if longSide >= 3800 || shortSide >= 2100 { return "4K" }
        if longSide >= 1900 || shortSide >= 1050 { return "1080p" }
        if longSide >= 1260 || shortSide >= 700 { return "720p" }
        if longSide > 0 && shortSide > 0 { return "\(width)×\(height)" }
        return "HD"
    }

    public static func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(round(seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    public static func formatFileSize(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "—" }
        let kb = Double(bytes) / 1024.0
        if kb < 1024.0 {
            return String(format: "%.0f KB", kb)
        }
        let mb = kb / 1024.0
        if mb < 1024.0 {
            return String(format: "%.1f MB", mb)
        }
        return String(format: "%.2f GB", mb / 1024.0)
    }

    public static func aspectLabel(for size: CGSize) -> String {
        guard size.width > 1, size.height > 1 else { return "9:16" }
        let r = size.width / size.height
        let known: [(CGFloat, String)] = [
            (9.0 / 16.0, "9:16"),
            (16.0 / 9.0, "16:9"),
            (3.0 / 4.0, "3:4"),
            (4.0 / 3.0, "4:3"),
            (1.0, "1:1"),
            (2.39, "2.39:1"),
            (1.0 / 2.39, "1:2.39")
        ]
        if let best = known.min(by: { abs($0.0 - r) < abs($1.0 - r) }), abs(best.0 - r) < 0.045 {
            return best.1
        }
        if r < 1.0 {
            return String(format: "1:%.2f", 1.0 / r)
        }
        return String(format: "%.2f:1", r)
    }
}

// MARK: - Smart QR & Barcode Payload Models, Universal Parser & Multi-QR Selector (Pure Foundation — Unit Tested on CI)
public enum QRCodePayloadKind: Equatable, Sendable {
    case webURL(urlString: String, displayHostPath: String)
    case deepLink(urlString: String, schemeLabel: String)
    case wifi(ssid: String, password: String, security: String, isHidden: Bool)
    case vietQR(bankName: String?, accountNumber: String?, amountText: String?, noteText: String?, rawPayload: String)
    case cccdVN(idNumber: String, fullName: String, birthDate: String, gender: String, address: String, issueDate: String)
    case geoLocation(latitude: Double, longitude: Double, label: String?)
    case calendarEvent(title: String, startText: String?, location: String?, rawEvent: String)
    case otpAuth(issuer: String, account: String, rawURI: String)
    case contact(displayName: String, phone: String?, email: String?, rawContact: String)
    case productBarcode(code: String, formatLabel: String)
    case plainText(String)
}

public struct QRNormalizedQuad: Equatable, Sendable {
    public let topLeft: CGPoint
    public let topRight: CGPoint
    public let bottomRight: CGPoint
    public let bottomLeft: CGPoint
    public let topControl: CGPoint
    public let rightControl: CGPoint
    public let bottomControl: CGPoint
    public let leftControl: CGPoint
    public let isCurved: Bool

    public init(
        topLeft: CGPoint,
        topRight: CGPoint,
        bottomRight: CGPoint,
        bottomLeft: CGPoint,
        topControl: CGPoint? = nil,
        rightControl: CGPoint? = nil,
        bottomControl: CGPoint? = nil,
        leftControl: CGPoint? = nil,
        isCurved: Bool = false
    ) {
        self.topLeft = topLeft
        self.topRight = topRight
        self.bottomRight = bottomRight
        self.bottomLeft = bottomLeft
        self.topControl = topControl ?? CGPoint(x: (topLeft.x + topRight.x) * 0.5, y: (topLeft.y + topRight.y) * 0.5)
        self.rightControl = rightControl ?? CGPoint(x: (topRight.x + bottomRight.x) * 0.5, y: (topRight.y + bottomRight.y) * 0.5)
        self.bottomControl = bottomControl ?? CGPoint(x: (bottomRight.x + bottomLeft.x) * 0.5, y: (bottomRight.y + bottomLeft.y) * 0.5)
        self.leftControl = leftControl ?? CGPoint(x: (bottomLeft.x + topLeft.x) * 0.5, y: (bottomLeft.y + topLeft.y) * 0.5)
        self.isCurved = isCurved
    }

    public init(rect: CGRect) {
        self.init(
            topLeft: CGPoint(x: rect.minX, y: rect.minY),
            topRight: CGPoint(x: rect.maxX, y: rect.minY),
            bottomRight: CGPoint(x: rect.maxX, y: rect.maxY),
            bottomLeft: CGPoint(x: rect.minX, y: rect.maxY),
            isCurved: false
        )
    }

    public var boundingRect: CGRect {
        let pts = [topLeft, topRight, bottomRight, bottomLeft, topControl, rightControl, bottomControl, leftControl]
        var minX: CGFloat = 1.0
        var minY: CGFloat = 1.0
        var maxX: CGFloat = 0.0
        var maxY: CGFloat = 0.0
        for p in pts {
            if p.x < minX { minX = p.x }
            if p.y < minY { minY = p.y }
            if p.x > maxX { maxX = p.x }
            if p.y > maxY { maxY = p.y }
        }
        let cx = max(0.0, min(1.0, minX))
        let cy = max(0.0, min(1.0, minY))
        return CGRect(
            x: cx,
            y: cy,
            width: max(0.0, min(1.0 - cx, maxX - cx)),
            height: max(0.0, min(1.0 - cy, maxY - cy))
        )
    }
}

public struct DetectedQRCode: Equatable, Sendable, Identifiable {
    public var id: String { rawValue }
    public let rawValue: String
    public let kind: QRCodePayloadKind
    /// Normalized top-left coordinates [0, 1] matching camera viewfinder / photo buffer space.
    public let normalizedBoundingBox: CGRect
    /// Exact 4-corner perspective (or C++ curved) contour in normalized top-left [0, 1] photo space when available.
    public let normalizedQuad: QRNormalizedQuad?
    public let symbologyLabel: String
    public let timestamp: TimeInterval

    public init(
        rawValue: String,
        kind: QRCodePayloadKind,
        normalizedBoundingBox: CGRect,
        normalizedQuad: QRNormalizedQuad? = nil,
        symbologyLabel: String = "QR",
        timestamp: TimeInterval = 0
    ) {
        self.rawValue = rawValue
        self.kind = kind
        self.normalizedBoundingBox = normalizedBoundingBox
        self.normalizedQuad = normalizedQuad
        self.symbologyLabel = symbologyLabel
        self.timestamp = timestamp
    }

    public var pillTitle: String {
        switch kind {
        case .webURL(_, let displayHostPath):
            return displayHostPath
        case .deepLink(let urlString, let schemeLabel):
            if urlString.lowercased().hasPrefix("tel:") {
                let phone = String(urlString.dropFirst(4))
                return "Gọi \(phone)"
            }
            if urlString.lowercased().hasPrefix("mailto:") {
                let addr = String(urlString.dropFirst(7)).components(separatedBy: "?").first ?? ""
                return addr.isEmpty ? "Gửi Email" : addr
            }
            return schemeLabel
        case .wifi(let ssid, _, _, _):
            return ssid.isEmpty ? "Mạng Wi-Fi" : "Wi-Fi · \(ssid)"
        case .vietQR(let bankName, let accountNumber, let amountText, _, _):
            var parts: [String] = []
            parts.append(bankName ?? "VietQR")
            if let amountText, !amountText.isEmpty {
                parts.append(amountText)
            } else if let accountNumber, !accountNumber.isEmpty {
                parts.append(accountNumber)
            }
            return parts.joined(separator: " · ")
        case .cccdVN(_, let fullName, _, _, _, _):
            return fullName.isEmpty ? "CCCD Việt Nam" : "CCCD · \(fullName)"
        case .geoLocation(let lat, let lon, let label):
            if let label, !label.isEmpty { return "Bản đồ · \(label)" }
            return String(format: "Bản đồ · %.4f, %.4f", lat, lon)
        case .calendarEvent(let title, _, _, _):
            return title.isEmpty ? "Sự kiện lịch" : "Lịch · \(title)"
        case .otpAuth(let issuer, let account, _):
            let tag = issuer.isEmpty ? account : (account.isEmpty ? issuer : "\(issuer) (\(account))")
            return tag.isEmpty ? "Mã bảo mật 2FA" : "2FA · \(tag)"
        case .contact(let displayName, let phone, _, _):
            if !displayName.isEmpty { return "Liên hệ · \(displayName)" }
            if let phone, !phone.isEmpty { return "Liên hệ · \(phone)" }
            return "Danh bạ"
        case .productBarcode(let code, let formatLabel):
            return "\(formatLabel) · \(code)"
        case .plainText(let text):
            let compact = text
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return compact.isEmpty ? "Mã QR" : compact
        }
    }

    public var categoryLabel: String {
        switch kind {
        case .webURL: return "Liên kết Web"
        case .deepLink(_, let schemeLabel): return schemeLabel
        case .wifi: return "Wi-Fi"
        case .vietQR(let bankName, _, _, _, _):
            return bankName.map { "VietQR · \($0)" } ?? "VietQR / Ngân hàng"
        case .cccdVN: return "Căn cước công dân"
        case .geoLocation: return "Vị trí bản đồ"
        case .calendarEvent: return "Sự kiện lịch"
        case .otpAuth: return "Xác thực 2 lớp (2FA)"
        case .contact: return "Danh bạ"
        case .productBarcode(_, let formatLabel): return "Mã vạch \(formatLabel)"
        case .plainText: return "Nội dung QR"
        }
    }

    public var iconName: String {
        switch kind {
        case .webURL: return "safari"
        case .deepLink(let urlString, _):
            let lower = urlString.lowercased()
            if lower.hasPrefix("tel:") { return "phone.fill" }
            if lower.hasPrefix("mailto:") { return "envelope.fill" }
            if lower.hasPrefix("sms:") || lower.hasPrefix("smsto:") { return "message.fill" }
            return "arrow.up.forward.app"
        case .wifi: return "wifi"
        case .vietQR: return "qrcode"
        case .cccdVN: return "person.text.rectangle"
        case .geoLocation: return "map.fill"
        case .calendarEvent: return "calendar"
        case .otpAuth: return "key.fill"
        case .contact: return "person.crop.circle"
        case .productBarcode: return "barcode"
        case .plainText: return "doc.text"
        }
    }

    public var openableURL: URL? {
        switch kind {
        case .webURL(let urlString, _):
            return URL(string: urlString)
        case .deepLink(let urlString, _):
            return URL(string: urlString)
        case .geoLocation(let lat, let lon, _):
            return URL(string: String(format: "https://maps.apple.com/?ll=%.6f,%.6f", lat, lon))
        case .productBarcode(let code, _):
            let encoded = code.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? code
            return URL(string: "https://www.google.com/search?q=\(encoded)")
        case .wifi, .vietQR, .cccdVN, .calendarEvent, .otpAuth, .contact, .plainText:
            return nil
        }
    }

    public var copyableText: String {
        switch kind {
        case .webURL(let urlString, _): return urlString
        case .deepLink(let urlString, _): return urlString
        case .wifi(let ssid, let password, _, _): return password.isEmpty ? ssid : password
        case .vietQR(_, let accountNumber, _, _, let raw):
            return (accountNumber?.isEmpty == false) ? accountNumber! : raw
        case .cccdVN(let idNumber, _, _, _, _, _): return idNumber
        case .geoLocation(let lat, let lon, _): return String(format: "%.6f, %.6f", lat, lon)
        case .calendarEvent(_, _, _, let raw): return raw
        case .otpAuth(_, _, let rawURI): return rawURI
        case .contact(_, let phone, _, let raw): return (phone?.isEmpty == false) ? phone! : raw
        case .productBarcode(let code, _): return code
        case .plainText(let text): return text
        }
    }

    public var copySuccessMessage: String {
        switch kind {
        case .webURL, .deepLink: return "Đã sao chép liên kết"
        case .wifi(_, let password, _, _): return password.isEmpty ? "Đã sao chép tên Wi-Fi" : "Đã sao chép mật khẩu Wi-Fi"
        case .vietQR(_, let accountNumber, _, _, _):
            return (accountNumber?.isEmpty == false) ? "Đã sao chép STK \(accountNumber!)" : "Đã sao chép chuỗi VietQR"
        case .cccdVN(let idNumber, _, _, _, _, _): return "Đã sao chép số CCCD \(idNumber)"
        case .geoLocation: return "Đã sao chép tọa độ"
        case .calendarEvent: return "Đã sao chép sự kiện"
        case .otpAuth: return "Đã sao chép liên kết 2FA"
        case .contact(_, let phone, _, _): return (phone?.isEmpty == false) ? "Đã sao chép SĐT \(phone!)" : "Đã sao chép danh bạ"
        case .productBarcode(let code, _): return "Đã sao chép mã \(code)"
        case .plainText: return "Đã sao chép nội dung QR"
        }
    }
}

/// Thermal-aware scan cadence & heavy-pass gating policy to prevent heating / battery drain during idle photography.
public struct QRThermalCadencePolicy: Sendable {
    public enum ThermalLevel: Int, Sendable {
        case nominal = 0
        case fair = 1
        case serious = 2
        case critical = 3
    }

    public static func scanInterval(thermal: ThermalLevel, hasActiveDetection: Bool) -> TimeInterval? {
        switch thermal {
        case .nominal:
            return hasActiveDetection ? 0.125 : 0.28
        case .fair:
            return hasActiveDetection ? 0.20 : 0.48
        case .serious:
            return hasActiveDetection ? 0.35 : 0.90
        case .critical:
            return nil // Pause scanning cleanly when device is thermally critical
        }
    }

    /// Returns which fallback pass should run on an idle miss tick:
    /// 0 = skip fallback (Pass 1 only), 2 = zoomed high-contrast center pass, 3 = inverted dark-mode pass.
    /// Runs fallback lazily (every 3rd miss tick under nominal, 5th under fair, disabled under serious/critical)
    /// cutting idle GPU CoreImage load by ~75% compared to running fallback on every frame.
    public static func fallbackPassKind(thermal: ThermalLevel, missCounter: UInt64) -> Int {
        switch thermal {
        case .nominal:
            guard missCounter > 0, missCounter.isMultiple(of: 3) else { return 0 }
            let slot = missCounter / 3
            return slot.isMultiple(of: 2) ? 3 : 2
        case .fair:
            guard missCounter > 0, missCounter.isMultiple(of: 5) else { return 0 }
            let slot = missCounter / 5
            return slot.isMultiple(of: 2) ? 3 : 2
        case .serious, .critical:
            return 0
        }
    }
}

/// Deterministic, flicker-free selector when multiple QR / barcodes appear simultaneously in one frame.
/// - Deduplicates identical payloads (keeping the largest/most central box)
/// - Preserves explicit user tap-to-pin selection while visible
/// - Applies spatial hysteresis (+0.12 center-distance sticky bonus) to prevent oscillation between adjacent QRs
public struct QRCodeMultiSelector: Sendable {
    public struct SelectionResult: Equatable, Sendable {
        public let primary: DetectedQRCode?
        public let allCodes: [DetectedQRCode]
        public let isUserPinned: Bool
    }

    public private(set) var activeRawValue: String? = nil
    public private(set) var userPinnedRawValue: String? = nil

    public init() {}

    public mutating func pin(rawValue: String?) {
        userPinnedRawValue = rawValue
        if let rawValue {
            activeRawValue = rawValue
        }
    }

    public mutating func reset() {
        activeRawValue = nil
        userPinnedRawValue = nil
    }

    public mutating func select(
        from candidates: [DetectedQRCode],
        suppressedRawValue: String? = nil
    ) -> SelectionResult {
        // 1. Deduplicate identical payloads (prefer closest to center) & filter suppressed payload
        var uniqueByPayload: [String: DetectedQRCode] = [:]
        for item in candidates {
            if let suppressed = suppressedRawValue, item.rawValue == suppressed { continue }
            if let existing = uniqueByPayload[item.rawValue] {
                if centerDistance(item.normalizedBoundingBox) < centerDistance(existing.normalizedBoundingBox) {
                    uniqueByPayload[item.rawValue] = item
                }
            } else {
                uniqueByPayload[item.rawValue] = item
            }
        }

        // Order consistently: top-to-bottom, left-to-right (stable list order in tray sheet), capped at 8
        let deduped = Array(
            uniqueByPayload.values.sorted { a, b in
                let da = score(for: a, isSticky: false)
                let db = score(for: b, isSticky: false)
                if abs(da - db) > 1e-4 { return da < db }
                return a.rawValue < b.rawValue
            }.prefix(8)
        )

        guard !deduped.isEmpty else {
            activeRawValue = nil
            userPinnedRawValue = nil
            return SelectionResult(primary: nil, allCodes: [], isUserPinned: false)
        }

        // 2. Respect explicit user tap-to-pin as long as that QR remains visible
        if let pinned = userPinnedRawValue,
           let matchedPinned = deduped.first(where: { $0.rawValue == pinned }) {
            activeRawValue = matchedPinned.rawValue
            return SelectionResult(primary: matchedPinned, allCodes: deduped, isUserPinned: true)
        } else {
            userPinnedRawValue = nil
        }

        // 3. Pick best candidate with hysteresis sticky bonus so two equidistant QRs never flicker
        let chosen = deduped.min { a, b in
            let sa = score(for: a, isSticky: a.rawValue == activeRawValue)
            let sb = score(for: b, isSticky: b.rawValue == activeRawValue)
            if abs(sa - sb) > 1e-4 { return sa < sb }
            return a.rawValue < b.rawValue
        } ?? deduped[0]

        activeRawValue = chosen.rawValue
        return SelectionResult(primary: chosen, allCodes: deduped, isUserPinned: false)
    }

    private func centerDistance(_ box: CGRect) -> CGFloat {
        hypot(box.midX - 0.5, box.midY - 0.5)
    }

    /// Lower score wins: distance to viewfinder center minus mild size preference minus sticky hysteresis bonus.
    private func score(for code: DetectedQRCode, isSticky: Bool) -> CGFloat {
        let dist = centerDistance(code.normalizedBoundingBox)
        let area = max(0.0, min(1.0, code.normalizedBoundingBox.width * code.normalizedBoundingBox.height))
        let sizeBonus = min(0.08, sqrt(area) * 0.14)
        let stickyBonus: CGFloat = isSticky ? 0.12 : 0.0
        return dist - sizeBonus - stickyBonus
    }
}

public enum QRCodePayloadParser {
    /// Common Vietnam NAPAS 247 Bank BIN -> Short Brand Name map (VietQR EMVCo Tag 38.01.00)
    private static let vietnamBankBINMap: [String: String] = [
        "970422": "MB Bank",
        "970436": "Vietcombank",
        "970407": "Techcombank",
        "970415": "VietinBank",
        "970418": "BIDV",
        "970405": "Agribank",
        "970416": "ACB",
        "970432": "VPBank",
        "970423": "TPBank",
        "970403": "Sacombank",
        "970437": "HDBank",
        "970441": "VIB",
        "970426": "MSB",
        "970448": "OCB",
        "970431": "Eximbank",
        "970443": "SHB",
        "970428": "Nam A Bank",
        "970454": "BVBank",
        "970449": "LPBank",
        "970440": "SeABank",
        "970425": "ABBank",
        "970409": "Bac A Bank",
        "970412": "PVcomBank",
        "970414": "OceanBank",
        "970424": "Shinhan Bank",
        "970458": "UOB",
        "970427": "VietABank",
        "970433": "VietBank",
        "970452": "KienlongBank",
        "970438": "BaoViet Bank",
        "970406": "DongA Bank",
        "970429": "SCB",
        "970439": "Public Bank",
        "970457": "Woori Bank",
        "422589": "CIMB",
        "546034": "CAKE by VPBank",
        "546035": "Ubank by VPBank",
        "963388": "Timo"
    ]

    public static func parse(_ rawInput: String, symbologyLabel: String = "QR") -> QRCodePayloadKind {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .plainText("") }

        // 0. 1D Retail / Product Barcode (EAN-13, EAN-8, UPC-E, Code 128, Code 39)
        let is1D = ["EAN-13", "EAN-8", "UPC-E", "Code 128", "Code 39"].contains(symbologyLabel)
        if is1D && !trimmed.contains("://") && !trimmed.contains(" ") {
            return .productBarcode(code: trimmed, formatLabel: symbologyLabel)
        }

        let upper = trimmed.uppercased()

        // 1. Wi-Fi QR: WIFI:T:WPA;S:MyNetwork;P:Secret;H:false;;
        if upper.hasPrefix("WIFI:") {
            let fields = parseDelimitedFields(String(trimmed.dropFirst(5)))
            let ssid = fields["S"] ?? ""
            let password = fields["P"] ?? ""
            let security = fields["T"] ?? "NOPASS"
            let hidden = (fields["H"]?.lowercased() == "true")
            return .wifi(ssid: ssid, password: password, security: security, isHidden: hidden)
        }

        // 2. VietQR / EMVCo Banking QR (starts with 000201 + NAPAS AID / VN country code)
        if isEMVCoVietQR(trimmed) {
            let tlv = parseEMVCoTLV(trimmed)
            var bankName: String? = nil
            var accountNumber: String? = nil
            if let merchantInfo = tlv["38"] {
                let m38 = parseEMVCoTLV(merchantInfo)
                if let beneficiary = m38["01"] {
                    let benTLV = parseEMVCoTLV(beneficiary)
                    if let bin = benTLV["00"] {
                        bankName = vietnamBankBINMap[bin] ?? "Ngân hàng (\(bin))"
                    }
                    if let acc = benTLV["01"], !acc.isEmpty {
                        accountNumber = acc
                    }
                }
            }
            let amountText = tlv["54"].flatMap { formatVNDAmount($0) }
            var noteText: String? = nil
            if let additional = tlv["62"] {
                let sub = parseEMVCoTLV(additional)
                if let purpose = sub["08"], !purpose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    noteText = purpose.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            return .vietQR(
                bankName: bankName,
                accountNumber: accountNumber,
                amountText: amountText,
                noteText: noteText,
                rawPayload: trimmed
            )
        }

        // 3. Vietnam Chip Citizen ID Card (CCCD: 12-digit ID|oldCMND|FullName|ddMMyyyy|Gender|Address|IssueDate)
        if let cccd = parseVietnamCCCD(trimmed) {
            return cccd
        }

        // 4. 2FA Authenticator URI (otpauth://totp/... or otpauth://hotp/...)
        if let otp = parseOTPAuth(trimmed) {
            return otp
        }

        // 5. Geo Location QR (geo:10.7769,106.7009?q=...)
        if let geo = parseGeoURI(trimmed) {
            return geo
        }

        // 6. Calendar Event (BEGIN:VEVENT or BEGIN:VCALENDAR containing VEVENT)
        if upper.hasPrefix("BEGIN:VEVENT") || (upper.hasPrefix("BEGIN:VCALENDAR") && upper.contains("BEGIN:VEVENT")) {
            return parseCalendarEvent(trimmed)
        }

        // 7. Contact QR (BEGIN:VCARD or MECARD:)
        if upper.hasPrefix("BEGIN:VCARD") {
            return parseVCardContact(trimmed)
        }
        if upper.hasPrefix("MECARD:") {
            return parseMeCardContact(trimmed)
        }

        // 8. MATMSG Email QR (MATMSG:TO:a@b.com;SUB:Hi;BODY:Hello;;)
        if upper.hasPrefix("MATMSG:") {
            let fields = parseDelimitedFields(String(trimmed.dropFirst(7)))
            if let to = fields["TO"], !to.isEmpty {
                var comps = URLComponents()
                comps.scheme = "mailto"
                comps.path = to
                var items: [URLQueryItem] = []
                if let sub = fields["SUB"], !sub.isEmpty { items.append(URLQueryItem(name: "subject", value: sub)) }
                if let body = fields["BODY"], !body.isEmpty { items.append(URLQueryItem(name: "body", value: body)) }
                if !items.isEmpty { comps.queryItems = items }
                let mailURL = comps.url?.absoluteString ?? "mailto:\(to)"
                return .deepLink(urlString: mailURL, schemeLabel: "Email")
            }
        }

        // 9. Web URL (explicit http/https)
        let lower = trimmed.lowercased()
        if (lower.hasPrefix("https://") || lower.hasPrefix("http://")),
           let url = URL(string: trimmed),
           let host = url.host, !host.isEmpty {
            return .webURL(urlString: trimmed, displayHostPath: conciseHostPath(for: url))
        }

        // 10. Known actionable deep link / tel / mailto / sms / VN e-wallets / social schemes
        if let colonIndex = trimmed.firstIndex(of: ":") {
            let scheme = String(trimmed[..<colonIndex]).lowercased()
            let allowedSchemes: [String: String] = [
                "tel": "Gọi điện",
                "mailto": "Email",
                "sms": "Tin nhắn",
                "smsto": "Tin nhắn",
                "facetime": "FaceTime",
                "zalo": "Mở Zalo",
                "zalopay": "Mở ZaloPay",
                "momo": "Mở MoMo",
                "vnpay": "Mở VNPay",
                "shopeepay": "Mở ShopeePay",
                "fb": "Mở Facebook",
                "instagram": "Mở Instagram",
                "tiktok": "Mở TikTok",
                "youtube": "Mở YouTube",
                "tg": "Mở Telegram",
                "whatsapp": "Mở WhatsApp",
                "maps": "Mở Bản đồ"
            ]
            if let label = allowedSchemes[scheme] {
                let normalizedURLString: String
                if scheme == "smsto" {
                    let rest = String(trimmed[trimmed.index(after: colonIndex)...])
                    let phone = rest.components(separatedBy: ":").first ?? rest
                    normalizedURLString = "sms:\(phone)"
                } else {
                    normalizedURLString = trimmed
                }
                if URL(string: normalizedURLString) != nil {
                    return .deepLink(urlString: normalizedURLString, schemeLabel: label)
                }
            }
        }

        // 11. Bare domain URL (e.g., "www.apple.com/vn" or "shopee.vn/product") without whitespace
        if !trimmed.contains(where: { $0.isWhitespace || $0.isNewline }),
           looksLikeBareDomain(trimmed),
           let url = URL(string: "https://\(trimmed)"),
           let host = url.host, !host.isEmpty {
            return .webURL(urlString: url.absoluteString, displayHostPath: conciseHostPath(for: url))
        }

        return .plainText(trimmed)
    }

    /// Projects a Vision normalized bottom-left bounding box back to full-frame top-left normalized [0, 1] coordinates.
    public static func visionRectToFullFrameTopLeft(
        _ visionRect: CGRect,
        subCropTopLeft: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    ) -> CGRect {
        let localTopLeft = CGRect(
            x: visionRect.minX,
            y: 1.0 - visionRect.maxY,
            width: visionRect.width,
            height: visionRect.height
        )
        let x = subCropTopLeft.minX + localTopLeft.minX * subCropTopLeft.width
        let y = subCropTopLeft.minY + localTopLeft.minY * subCropTopLeft.height
        let w = localTopLeft.width * subCropTopLeft.width
        let h = localTopLeft.height * subCropTopLeft.height
        let clampedX = max(0.0, min(1.0, x))
        let clampedY = max(0.0, min(1.0, y))
        let clampedW = max(0.0, min(1.0 - clampedX, w))
        let clampedH = max(0.0, min(1.0 - clampedY, h))
        return CGRect(x: clampedX, y: clampedY, width: clampedW, height: clampedH)
    }

    /// Projects a Vision normalized bottom-left corner point (e.g. `VNBarcodeObservation.topLeft`)
    /// back to full-frame top-left normalized `[0, 1]` coordinates.
    public static func visionPointToFullFrameTopLeft(
        _ visionPoint: CGPoint,
        subCropTopLeft: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    ) -> CGPoint {
        let localX = visionPoint.x
        let localY = 1.0 - visionPoint.y
        let fx = subCropTopLeft.minX + localX * subCropTopLeft.width
        let fy = subCropTopLeft.minY + localY * subCropTopLeft.height
        return CGPoint(x: max(0.0, min(1.0, fx)), y: max(0.0, min(1.0, fy)))
    }

    private static func conciseHostPath(for url: URL) -> String {
        var host = url.host ?? url.absoluteString
        if host.lowercased().hasPrefix("www.") {
            host = String(host.dropFirst(4))
        }
        let path = url.path
        if path.isEmpty || path == "/" {
            return host
        }
        let combined = "\(host)\(path)"
        if combined.count > 44 {
            return String(combined.prefix(43)) + "…"
        }
        return combined
    }

    private static func looksLikeBareDomain(_ text: String) -> Bool {
        guard text.contains("."), !text.hasPrefix("."), !text.hasSuffix(".") else { return false }
        let hostPart = text.split(separator: "/", maxSplits: 1).first.map(String.init) ?? text
        let labels = hostPart.split(separator: ".")
        guard labels.count >= 2, let tld = labels.last else { return false }
        let tldStr = String(tld).lowercased()
        guard tldStr.count >= 2 && tldStr.count <= 12 && tldStr.allSatisfy({ $0.isASCII && $0.isLetter }) else {
            return false
        }
        let commonTLDs: Set<String> = [
            "com", "vn", "net", "org", "io", "co", "app", "dev", "ai", "edu", "gov",
            "info", "me", "tv", "gg", "ly", "be", "to", "shop", "store", "site", "online", "xyz", "page"
        ]
        return commonTLDs.contains(tldStr) || hostPart.lowercased().hasPrefix("www.")
    }

    private static func parseDelimitedFields(_ body: String) -> [String: String] {
        var result: [String: String] = [:]
        var key = ""
        var value = ""
        var readingKey = true
        var escaping = false

        for ch in body {
            if escaping {
                if readingKey { key.append(ch) } else { value.append(ch) }
                escaping = false
                continue
            }
            if ch == "\\" {
                escaping = true
                continue
            }
            if readingKey && ch == ":" {
                readingKey = false
                continue
            }
            if !readingKey && ch == ";" {
                let k = key.trimmingCharacters(in: .whitespaces).uppercased()
                if !k.isEmpty { result[k] = value }
                key = ""
                value = ""
                readingKey = true
                continue
            }
            if readingKey { key.append(ch) } else { value.append(ch) }
        }
        let trailingKey = key.trimmingCharacters(in: .whitespaces).uppercased()
        if !trailingKey.isEmpty && !readingKey {
            result[trailingKey] = value
        }
        return result
    }

    private static func isEMVCoVietQR(_ text: String) -> Bool {
        guard text.hasPrefix("000201"), text.count >= 36 else { return false }
        let upper = text.uppercased()
        return upper.contains("A000000727") || upper.contains("QRIBFTTA") || upper.contains("QRIBFTTC") || upper.contains("5802VN")
    }

    private static func parseEMVCoTLV(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        let chars = Array(text)
        var i = 0
        while i + 4 <= chars.count {
            let tag = String(chars[i..<(i + 2)])
            let lenStr = String(chars[(i + 2)..<(i + 4)])
            guard let len = Int(lenStr), len >= 0, i + 4 + len <= chars.count else { break }
            let val = String(chars[(i + 4)..<(i + 4 + len)])
            out[tag] = val
            i += 4 + len
        }
        return out
    }

    private static func formatVNDAmount(_ rawAmount: String) -> String? {
        let cleaned = rawAmount.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let numeric = Double(cleaned), numeric.isFinite, numeric > 0 else { return nil }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = "."
        formatter.maximumFractionDigits = 0
        let formatted = formatter.string(from: NSNumber(value: round(numeric))) ?? cleaned
        return "\(formatted)đ"
    }

    private static func parseVietnamCCCD(_ text: String) -> QRCodePayloadKind? {
        let parts = text.components(separatedBy: "|")
        guard parts.count >= 7 else { return nil }
        let id = parts[0].trimmingCharacters(in: .whitespaces)
        guard id.count == 12, id.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        let fullName = parts[2].trimmingCharacters(in: .whitespaces)
        guard !fullName.isEmpty else { return nil }
        let birthDate = formatCCCDDate(parts[3].trimmingCharacters(in: .whitespaces))
        let gender = parts[4].trimmingCharacters(in: .whitespaces)
        let address = parts[5].trimmingCharacters(in: .whitespaces)
        let issueDate = formatCCCDDate(parts[6].trimmingCharacters(in: .whitespaces))
        return .cccdVN(
            idNumber: id,
            fullName: fullName,
            birthDate: birthDate,
            gender: gender,
            address: address,
            issueDate: issueDate
        )
    }

    private static func formatCCCDDate(_ raw: String) -> String {
        guard raw.count == 8, raw.allSatisfy({ $0.isASCII && $0.isNumber }) else { return raw }
        let chars = Array(raw)
        return "\(String(chars[0..<2]))/\(String(chars[2..<4]))/\(String(chars[4..<8]))"
    }

    private static func parseOTPAuth(_ text: String) -> QRCodePayloadKind? {
        let lower = text.lowercased()
        guard lower.hasPrefix("otpauth://totp/") || lower.hasPrefix("otpauth://hotp/"),
              let comps = URLComponents(string: text) else { return nil }
        let rawLabel = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let decodedLabel = rawLabel.removingPercentEncoding ?? rawLabel
        var issuer = comps.queryItems?.first(where: { $0.name.lowercased() == "issuer" })?.value ?? ""
        var account = decodedLabel
        if let colon = decodedLabel.firstIndex(of: ":") {
            let prefix = String(decodedLabel[..<colon]).trimmingCharacters(in: .whitespaces)
            let suffix = String(decodedLabel[decodedLabel.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if issuer.isEmpty { issuer = prefix }
            account = suffix
        }
        return .otpAuth(issuer: issuer, account: account, rawURI: text)
    }

    private static func parseGeoURI(_ text: String) -> QRCodePayloadKind? {
        guard text.lowercased().hasPrefix("geo:") else { return nil }
        let body = String(text.dropFirst(4))
        let mainAndQuery = body.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        guard let firstPart = mainAndQuery.first else { return nil }
        let coordPart = String(firstPart)
        let coords = coordPart.split(separator: ",")
        guard coords.count >= 2,
              let lat = Double(coords[0].trimmingCharacters(in: .whitespaces)),
              let lon = Double(coords[1].trimmingCharacters(in: .whitespaces)),
              lat.isFinite, lon.isFinite, (-90...90).contains(lat), (-180...180).contains(lon) else {
            return nil
        }
        var label: String? = nil
        if mainAndQuery.count == 2 {
            let qItems = URLComponents(string: "https://x?\(mainAndQuery[1])")?.queryItems
            if let q = qItems?.first(where: { $0.name.lowercased() == "q" })?.value, !q.isEmpty {
                label = q
            }
        }
        return .geoLocation(latitude: lat, longitude: lon, label: label)
    }

    private static func parseCalendarEvent(_ text: String) -> QRCodePayloadKind {
        var title = ""
        var start: String? = nil
        var location: String? = nil
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            let upper = line.uppercased()
            if upper.hasPrefix("SUMMARY") {
                if let colon = line.firstIndex(of: ":") {
                    title = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                }
            } else if upper.hasPrefix("DTSTART") {
                if let colon = line.firstIndex(of: ":") {
                    start = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                }
            } else if upper.hasPrefix("LOCATION") {
                if let colon = line.firstIndex(of: ":") {
                    location = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                }
            }
        }
        return .calendarEvent(title: title, startText: start, location: location, rawEvent: text)
    }

    private static func parseVCardContact(_ text: String) -> QRCodePayloadKind {
        var displayName = ""
        var fallbackName = ""
        var phone: String? = nil
        var email: String? = nil

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            let upper = line.uppercased()
            guard let colon = line.firstIndex(of: ":") else { continue }
            let val = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            guard !val.isEmpty else { continue }

            if upper.hasPrefix("FN:") || upper.hasPrefix("FN;") {
                displayName = val
            } else if (upper.hasPrefix("N:") || upper.hasPrefix("N;")) && fallbackName.isEmpty {
                let parts = val.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                fallbackName = parts.joined(separator: " ")
            } else if (upper.hasPrefix("TEL:") || upper.hasPrefix("TEL;")) && phone == nil {
                phone = val
            } else if (upper.hasPrefix("EMAIL:") || upper.hasPrefix("EMAIL;")) && email == nil {
                email = val
            }
        }
        return .contact(
            displayName: displayName.isEmpty ? fallbackName : displayName,
            phone: phone,
            email: email,
            rawContact: text
        )
    }

    private static func parseMeCardContact(_ text: String) -> QRCodePayloadKind {
        let fields = parseDelimitedFields(String(text.dropFirst(7)))
        let rawName = fields["N"] ?? ""
        let nameParts = rawName.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let formattedName = nameParts.count == 2 ? "\(nameParts[1]) \(nameParts[0])" : rawName
        return .contact(
            displayName: formattedName,
            phone: fields["TEL"],
            email: fields["EMAIL"],
            rawContact: text
        )
    }
}

// MARK: - First-Launch Permission Onboarding State Machine (Pure Foundation — Unit Tested on CI)
public enum AppPermissionKind: String, CaseIterable, Identifiable, Sendable {
    case camera
    case photos
    case microphone

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .camera: return "Camera"
        case .photos: return "Thư viện ảnh"
        case .microphone: return "Micro"
        }
    }

    public var subtitle: String {
        switch self {
        case .camera:
            return "Mở khung ngắm thời gian thực, căn bố cục AI Neural Engine và quét mã QR."
        case .photos:
            return "Lưu ảnh RAW/HEIF, video và xem ảnh gần nhất. Vẫn chụp được nếu bỏ qua."
        case .microphone:
            return "Thu âm thanh Stereo và đo mức âm khi quay video & Dual Cam. Tùy chọn khi chụp ảnh."
        }
    }

    public var iconName: String {
        switch self {
        case .camera: return "camera.aperture"
        case .photos: return "photo.on.rectangle.angled"
        case .microphone: return "mic"
        }
    }

    public var isRequired: Bool {
        self == .camera
    }

    public var requirementTag: String {
        isRequired ? "BẮT BUỘC" : "TÙY CHỌN"
    }
}

public enum AppPermissionGrantState: Int, Equatable, Sendable {
    case notDetermined = 0
    case requesting = 1
    case granted = 2
    case limited = 3
    case denied = 4

    public var isSatisfied: Bool {
        self == .granted || self == .limited
    }

    public var needsSettingsRedirect: Bool {
        self == .denied
    }

    public var statusBadgeText: String? {
        switch self {
        case .granted: return "ĐÃ CẤP"
        case .limited: return "GIỚI HẠN"
        case .denied: return "CÀI ĐẶT ↗"
        case .requesting: return "ĐANG XIN…"
        case .notDetermined: return nil
        }
    }
}

public struct AppPermissionSnapshot: Equatable, Sendable {
    public var camera: AppPermissionGrantState
    public var photos: AppPermissionGrantState
    public var microphone: AppPermissionGrantState
    public var hasCompletedOnboarding: Bool

    public init(
        camera: AppPermissionGrantState = .notDetermined,
        photos: AppPermissionGrantState = .notDetermined,
        microphone: AppPermissionGrantState = .notDetermined,
        hasCompletedOnboarding: Bool = false
    ) {
        self.camera = camera
        self.photos = photos
        self.microphone = microphone
        self.hasCompletedOnboarding = hasCompletedOnboarding
    }

    public func state(for kind: AppPermissionKind) -> AppPermissionGrantState {
        switch kind {
        case .camera: return camera
        case .photos: return photos
        case .microphone: return microphone
        }
    }

    public mutating func setState(_ state: AppPermissionGrantState, for kind: AppPermissionKind) {
        switch kind {
        case .camera: camera = state
        case .photos: photos = state
        case .microphone: microphone = state
        }
    }

    public var grantedCount: Int {
        AppPermissionKind.allCases.reduce(0) { partial, kind in
            partial + (state(for: kind).isSatisfied ? 1 : 0)
        }
    }

    public var completionFraction: Double {
        Double(grantedCount) / Double(AppPermissionKind.allCases.count)
    }

    public var canEnterCamera: Bool {
        camera.isSatisfied
    }

    public var isAllSatisfied: Bool {
        grantedCount == AppPermissionKind.allCases.count
    }

    public var nextPendingPermission: AppPermissionKind? {
        for kind in AppPermissionKind.allCases {
            if state(for: kind) == .notDetermined {
                return kind
            }
        }
        return nil
    }

    /// Shows the Studio Permission Gate on first launch when any permission is undecided,
    /// or anytime required Camera access is not yet granted. Returning users who already
    /// granted Camera and answered optional prompts enter the viewfinder with zero friction.
    public var shouldPresentPermissionGate: Bool {
        if !camera.isSatisfied { return true }
        if !hasCompletedOnboarding && nextPendingPermission != nil { return true }
        return false
    }

    public var primaryCTATitle: String {
        if camera.needsSettingsRedirect {
            return "Mở Cài đặt Camera"
        }
        if let next = nextPendingPermission {
            if grantedCount == 0 {
                return "Tiếp tục & Cấp quyền"
            }
            if next == .camera {
                return "Cấp quyền Camera"
            }
            return "Cấp quyền \(next.title)"
        }
        return canEnterCamera ? "Bắt đầu chụp" : "Cấp quyền Camera"
    }

    public var headlineText: String {
        if isAllSatisfied {
            return "Ống kính đã sẵn sàng."
        }
        if camera.needsSettingsRedirect {
            return "Cần mở quyền Camera."
        }
        if camera.isSatisfied {
            return "Hoàn tất thiết lập."
        }
        return "Chuẩn bị ống kính."
    }

    public var subtitleText: String {
        if isAllSatisfied {
            return "Toàn bộ cảm biến AI, thư viện RAW và micro Stereo đã được kích hoạt."
        }
        if camera.needsSettingsRedirect {
            return "Bạn đã tắt quyền Camera trước đó. Mở Cài đặt iOS để bật lại cho AlignAI Studio."
        }
        return "Cấp quyền từng bước để mở khóa khung ngắm AI, lưu ảnh chất lượng cao và thu âm Stereo."
    }
}

// MARK: - Still-Photo Gallery QR Coordinate Mapping & Touch Hit-Testing (Pure Foundation — Unit Tested on CI)
public enum StillPhotoQRGeometry {
    /// Computes the exact `.aspectRatio(contentMode: .fit)` rectangle of an image inside a viewport container.
    public static func fittedImageRect(imageSize: CGSize, in containerSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else {
            return .zero
        }
        let scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        let fitW = imageSize.width * scale
        let fitH = imageSize.height * scale
        return CGRect(
            x: (containerSize.width - fitW) * 0.5,
            y: (containerSize.height - fitH) * 0.5,
            width: fitW,
            height: fitH
        )
    }

    /// Converts a touch point in viewport space (after centered `.scaleEffect(zoomScale)` + `.offset(panOffset)`)
    /// into normalized top-left `[0, 1] x [0, 1]` photo coordinates. Returns `nil` if the touch is outside the photo.
    public static func normalizedImagePoint(
        fromViewportLocation point: CGPoint,
        viewportSize: CGSize,
        imageSize: CGSize,
        zoomScale: CGFloat,
        panOffset: CGSize
    ) -> CGPoint? {
        let fitted = fittedImageRect(imageSize: imageSize, in: viewportSize)
        guard fitted.width > 0, fitted.height > 0 else { return nil }
        let safeZoom = max(0.01, zoomScale)
        let cx = viewportSize.width * 0.5
        let cy = viewportSize.height * 0.5
        let unzoomedX = cx + (point.x - panOffset.width - cx) / safeZoom
        let unzoomedY = cy + (point.y - panOffset.height - cy) / safeZoom
        let nx = (unzoomedX - fitted.minX) / fitted.width
        let ny = (unzoomedY - fitted.minY) / fitted.height
        guard nx >= -0.02, nx <= 1.02, ny >= -0.02, ny <= 1.02 else { return nil }
        return CGPoint(x: max(0.0, min(1.0, nx)), y: max(0.0, min(1.0, ny)))
    }

    /// Computes a clamped normalized top-left crop box centered on the user's touch for focused tiny-QR decoding.
    public static func normalizedTouchCropRect(around point: CGPoint, sideFraction: CGFloat = 0.42) -> CGRect {
        let side = max(0.18, min(0.85, sideFraction))
        let half = side * 0.5
        let clampedX = max(0.0, min(1.0 - side, point.x - half))
        let clampedY = max(0.0, min(1.0 - side, point.y - half))
        return CGRect(x: clampedX, y: clampedY, width: side, height: side)
    }

    /// Finds the QR/barcode at or near a pressed normalized photo point.
    /// 1) Direct containment wins (smallest box wins if nested).
    /// 2) Otherwise matches within an ergonomic thumb margin (`padding`), preferring nearest perimeter distance.
    public static func hitTest(
        normalizedPoint: CGPoint,
        in codes: [DetectedQRCode],
        padding: CGFloat = 0.105
    ) -> DetectedQRCode? {
        guard !codes.isEmpty else { return nil }

        let directHits = codes.filter { $0.normalizedBoundingBox.contains(normalizedPoint) }
        if !directHits.isEmpty {
            return directHits.min { a, b in
                let areaA = a.normalizedBoundingBox.width * a.normalizedBoundingBox.height
                let areaB = b.normalizedBoundingBox.width * b.normalizedBoundingBox.height
                if abs(areaA - areaB) > 1e-5 { return areaA < areaB }
                return a.rawValue < b.rawValue
            }
        }

        var bestCode: DetectedQRCode? = nil
        var bestDist: CGFloat = .greatestFiniteMagnitude
        for code in codes {
            let expanded = code.normalizedBoundingBox.insetBy(dx: -padding, dy: -padding)
            guard expanded.contains(normalizedPoint) else { continue }
            let dx = max(code.normalizedBoundingBox.minX - normalizedPoint.x, 0, normalizedPoint.x - code.normalizedBoundingBox.maxX)
            let dy = max(code.normalizedBoundingBox.minY - normalizedPoint.y, 0, normalizedPoint.y - code.normalizedBoundingBox.maxY)
            let edgeDist = hypot(dx, dy)
            if edgeDist < bestDist {
                bestDist = edgeDist
                bestCode = code
            }
        }
        return bestCode
    }

    public struct PaddedLiftBounds: Equatable, Sendable {
        public let pixelRectTopLeft: CGRect
        public let normalizedTopLeft: CGRect
    }

    /// Computes an integer-aligned padded pixel crop rect & its exact normalized top-left box
    /// so a 3D lifted cutout overlays the original photo at 0.0px drift without clipping outer glow.
    public static func paddedLiftBounds(
        fromNormalizedTopLeft box: CGRect,
        imageWidth: Int,
        imageHeight: Int,
        padFraction: CGFloat = 0.04,
        minPadPx: CGFloat = 16
    ) -> PaddedLiftBounds {
        let w = CGFloat(max(1, imageWidth))
        let h = CGFloat(max(1, imageHeight))
        let padX = max(minPadPx, box.width * w * padFraction)
        let padY = max(minPadPx, box.height * h * padFraction)

        let rawMinX = floor(box.minX * w - padX)
        let rawMinY = floor(box.minY * h - padY)
        let rawMaxX = ceil(box.maxX * w + padX)
        let rawMaxY = ceil(box.maxY * h + padY)

        let minX = max(0, min(w - 2, rawMinX))
        let minY = max(0, min(h - 2, rawMinY))
        let maxX = max(minX + 2, min(w, rawMaxX))
        let maxY = max(minY + 2, min(h, rawMaxY))

        let pxRect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        let normRect = CGRect(
            x: pxRect.minX / w,
            y: pxRect.minY / h,
            width: pxRect.width / w,
            height: pxRect.height / h
        )
        return PaddedLiftBounds(pixelRectTopLeft: pxRect, normalizedTopLeft: normRect)
    }

    /// If a foreground subject cutout (e.g., a cafe QR standee or payment card) encloses a detected QR code,
    /// returns that linked QR so the user gets both the 3D lifted silhouette AND instant QR action.
    public static func findLinkedQR(
        insideSubjectNormalizedBox subjectBox: CGRect,
        codes: [DetectedQRCode]
    ) -> DetectedQRCode? {
        guard !codes.isEmpty, !subjectBox.isEmpty else { return nil }
        let generousBox = subjectBox.insetBy(dx: -0.02, dy: -0.02)
        let matching = codes.filter { qr in
            let c = CGPoint(x: qr.normalizedBoundingBox.midX, y: qr.normalizedBoundingBox.midY)
            return generousBox.contains(c)
        }
        return matching.max { a, b in
            let areaA = a.normalizedBoundingBox.width * a.normalizedBoundingBox.height
            let areaB = b.normalizedBoundingBox.width * b.normalizedBoundingBox.height
            return areaA < areaB
        }
    }
}
