import Foundation
import CoreGraphics
import simd

/// High-level photographic semantic domain used by the 3D Camera Framing Director.
/// Combines detections from COCO YOLO12s, OpenWorldPhotoYOLOE (143 classes), Vision,
/// and iOS 17+ VNGenerateForegroundInstanceMaskRequest into one unified ontology.
enum DirectorSubjectDomain: String, Sendable {
    case human
    case face
    case animal
    case pureFlower
    case pottedPlant
    case wideNature
    case architecture
    case food
    case vehicle
    case furniture
    case object
    case backgroundSurface
    case foregroundMask
}

/// Explicit 6-state compositional zoom decision driven by multi-candidate scene scoring,
/// clutter reduction, subject/group margins, and center-crop hardware optics.
enum DirectorZoomState: String, Sendable {
    case zoomIn = "ZOOM_IN"
    case noZoomNeeded = "NO_ZOOM"
    case zoomOut = "ZOOM_OUT"
    case noSubject = "NO_SUBJECT"
    case groupZoom = "GROUP_ZOOM"
    case panBeforeZoom = "PAN_BEFORE_ZOOM"

    var isZoomInFamily: Bool {
        self == .zoomIn || self == .groupZoom || self == .panBeforeZoom
    }
}

/// Diagnostic reason code recorded for every zoom decision (live debug HUD, logs, and CI benchmark).
enum ZoomReasonCode: String, Sendable {
    case zoomInSmallDistant = "ZOOM_IN_SMALL_DISTANT"
    case zoomInTrimClutter = "ZOOM_IN_TRIM_CLUTTER"
    case zoomInGroupTighten = "ZOOM_IN_GROUP_TIGHTEN"
    case panFirstOffCenter = "PAN_FIRST_OFFCENTER_CAP"
    case zoomOutBorderClipped = "ZOOM_OUT_BORDER_CLIPPED"
    case zoomOutOversized = "ZOOM_OUT_OVERSIZED"
    case zoomOutWideScene = "ZOOM_OUT_WIDE_SCENE"
    case noZoomIdealFraming = "NO_ZOOM_IDEAL_FRAMING"
    case noZoomInsufficientGain = "NO_ZOOM_INSUFFICIENT_GAIN"
    case noZoomNoClearSubject = "NO_ZOOM_NO_CLEAR_SUBJECT"
    case noZoomWideLandscape = "NO_ZOOM_WIDE_LANDSCAPE"
    case noZoomEdgeCutRisk = "NO_ZOOM_EDGE_CUT_RISK"
    case noZoomGroupTooWide = "NO_ZOOM_GROUP_TOO_WIDE"
    case noZoomClutteredScene = "NO_ZOOM_CLUTTERED_SCENE"
    case noZoomUpscaleCeiling = "NO_ZOOM_UPSCALE_CEILING"
    case noZoomDeadBand = "NO_ZOOM_DEADBAND"
    case noZoomTemporalHold = "NO_ZOOM_TEMPORAL_HOLD"
}

/// Per-rung candidate evaluation trace emitted by the compositional zoom optimizer.
struct ZoomCandidateTrace: Sendable {
    let zoom: CGFloat
    let totalScore: Double
    let fillScore: Double
    let clutterAfter: Double
    let clutterGain: Double
    let edgeCutPenalty: Double
    let qualityPenalty: Double
    let marginSafe: Bool
    let projectedFill: Double
}

/// Complete decision trace for why a zoom level was chosen or rejected.
struct ZoomDecisionTrace: Sendable {
    let state: DirectorZoomState
    let reasonCode: ZoomReasonCode
    let subjectFill: Double
    let projectedFill: Double
    let idealFill: Double
    let clutterBefore: Double
    let clutterAfter: Double
    let clutterRemoved: Double
    let distractorBoxes: [CGRect]
    let partialEdgeCutsBefore: Int
    let partialEdgeCutsAfter: Int
    let baselineScore: Double
    let bestScore: Double
    let scoreGain: Double
    let immediateSafeZoom: CGFloat
    let postPanZoom: CGFloat
    let centerCropMaxZoom: CGFloat
    let upscaleCeiling: CGFloat
    let predictedPostZoomFrame: CGRect
    let candidates: [ZoomCandidateTrace]
}

/// Unified detection entry passed into `CameraFramingDirector`.
struct DirectorDetection: Sendable {
    let label: String
    let localizedLabel: String
    let boundingBox: CGRect
    let anchor: CGPoint?
    let confidence: Double
    let domain: DirectorSubjectDomain
    var gazeX: Double = 0.0
    var isGroup: Bool = false
    var isAttentionOnly: Bool = false
    var companionBounds: [CGRect] = []
    var faceBounds: [CGRect] = []

    var area: Double { Double(max(0, boundingBox.width) * max(0, boundingBox.height)) }
    var center: CGPoint { CGPoint(x: boundingBox.midX, y: boundingBox.midY) }
}

/// Photographic role resolved by the director.
enum DirectorPhotographicRole: String, Sendable {
    case portrait
    case environmentalPortrait
    case group
    case animal
    case indoorRoom
    case aperture
    case flower
    case foliage
    case food
    case vehicle
    case object
    case skyLandscape
    case architecture
    case street
    case scene

    var intent: LocalCompositionIntent {
        switch self {
        case .portrait: return .portrait
        case .environmentalPortrait: return .environmentalPortrait
        case .group: return .group
        case .animal: return .animal
        case .indoorRoom, .architecture, .aperture: return .architecture
        case .flower, .foliage: return .closeUp
        case .food: return .food
        case .vehicle, .object: return .object
        case .skyLandscape, .scene: return .landscape
        case .street: return .street
        }
    }
}

/// User-selected or automatic composition preference forwarded into the 3D Director.
enum DirectorPreferredRule: String, Sendable {
    case auto
    case ruleOfThirds
    case goldenRatio
    case goldenSpiral
    case centerSymmetry
    case leadingLines
    case diagonal
    case frameInFrame
    case negativeSpace
    case lookingRoom

    func matches(_ style: DirectorCompositionStyle) -> Bool {
        switch self {
        case .auto: return false
        case .ruleOfThirds: return style == .ruleOfThirds || style == .lowHorizonSky || style == .highHorizonGround
        case .goldenRatio: return style == .goldenRatio
        case .goldenSpiral: return style == .goldenSpiral
        case .centerSymmetry:
            return style == .centerFocus || style == .symmetry || style == .mirrorHorizon ||
                style == .elevatedCenter || style == .groundedCenter
        case .leadingLines: return style == .leadingLines
        case .diagonal: return style == .diagonalDynamic
        case .frameInFrame: return style == .frameInFrame
        case .negativeSpace: return style == .negativeSpace || style == .openHeadroom
        case .lookingRoom: return style == .lookingRoom
        }
    }
}

/// Photographic composition style selected for target placement.
enum DirectorCompositionStyle: String, Sendable {
    case keepNatural = "Giữ khung tự nhiên"
    case neuralFreeform = "AI Bố cục tự do"
    case centerFocus = "Tập trung Tâm điểm"
    case elevatedCenter = "Tâm cao thanh thoát"
    case groundedCenter = "Tâm vững trọng tâm"
    case symmetry = "Đối xứng Trục giữa"
    case subtleBalance = "Cân bằng Lệch nhẹ"
    case negativeSpace = "Không gian âm tối giản"
    case openHeadroom = "Khoảng thở thoáng đỉnh"
    case diagonalDynamic = "Đường chéo năng động"
    case lookingRoom = "Khoảng thở hướng nhìn"
    case leadingLines = "Đường dẫn phối cảnh"
    case frameInFrame = "Khung trong khung"
    case ruleOfThirds = "Bố cục Một phần ba"
    case goldenRatio = "Tỉ lệ vàng"
    case goldenSpiral = "Xoắn ốc Fibonacci"
    case lowHorizonSky = "Chân trời thấp tôn mây trời"
    case highHorizonGround = "Chân trời cao tôn tiền cảnh"
    case mirrorHorizon = "Phản chiếu Đối xứng"
    case ultraWide = "Mở rộng Góc siêu rộng"
}

/// Output of the 3D Physical Camera Framing Director.
struct DirectorDecision: Sendable {
    let role: DirectorPhotographicRole
    let heroLabel: String
    let heroLocalizedLabel: String
    let heroBounds: CGRect
    let heroAnchor: CGPoint
    let destinationPoint: CGPoint
    let aimPointInSource: CGPoint
    let aimWorldRay: SIMD3<Double>
    let rotation: simd_quatd
    let recommendedZoom: CGFloat
    let confidence: Double
    let usesCenter: Bool
    let preservesOriginalFrame: Bool
    let ruleName: String
    let compositionStyle: DirectorCompositionStyle
    let explanation: String
    let detectedHorizonY: Double?
    var zoomState: DirectorZoomState = .noZoomNeeded
    var idealZoomAfterPan: CGFloat = 1.0
    var centerCropMaxZoom: CGFloat = 1.0
    var requiresPanBeforeZoom: Bool = false
    var centerCropVisibleFrame: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    var subjectFillMetric: Double = 0.0
    var targetFillMetric: Double = 0.0
    var allDetections: [DirectorDetection] = []
    var zoomTrace: ZoomDecisionTrace? = nil
}

/// Thread-safe multi-frame hysteresis, EMA scale smoothing, dead-band, and dwell stability for live camera re-evaluations.
/// Disabled by default for stateless single-photo benchmarks and unit tests so independent photos never cross-contaminate.
private final class DirectorTemporalState: @unchecked Sendable {
    static let shared = DirectorTemporalState()
    private let lock = NSLock()
    private var lastHeroBounds: CGRect?
    private var lastDomain: DirectorSubjectDomain?
    private var lastAnchor: CGPoint?
    private var lastDest: CGPoint?
    private var lastRole: DirectorPhotographicRole?
    private var lastZoom: CGFloat?
    private var lastZoomState: DirectorZoomState?
    private var lastTimestamp: TimeInterval = 0
    private var emaSubjectFill: Double?
    private var pendingZoomState: DirectorZoomState?
    private var pendingZoomTarget: CGFloat?
    private var pendingSinceTime: TimeInterval = 0
    private var pendingConsistentFrames: Int = 0

    func reset() {
        lock.lock()
        lastHeroBounds = nil
        lastDomain = nil
        lastAnchor = nil
        lastDest = nil
        lastRole = nil
        lastZoom = nil
        lastZoomState = nil
        lastTimestamp = 0
        emaSubjectFill = nil
        pendingZoomState = nil
        pendingZoomTarget = nil
        pendingSinceTime = 0
        pendingConsistentFrames = 0
        lock.unlock()
    }

    /// EMA smoothing (alpha = 0.28) on measured subject fill to damp frame-to-frame box jitter.
    func smoothSubjectFill(_ rawFill: Double, heroBounds: CGRect, domain: DirectorSubjectDomain, now: TimeInterval) -> Double {
        lock.lock()
        defer { lock.unlock() }
        guard now - lastTimestamp <= 4.5,
              let prevFill = emaSubjectFill,
              let prevBox = lastHeroBounds,
              let prevDom = lastDomain,
              (prevDom == domain || (prevDom == .human && domain == .face)) else {
            emaSubjectFill = rawFill
            return rawFill
        }
        let dCenter = hypot(Double(prevBox.midX - heroBounds.midX), Double(prevBox.midY - heroBounds.midY))
        guard dCenter <= 0.18 else {
            emaSubjectFill = rawFill
            return rawFill
        }
        let alpha = 0.28
        let next = prevFill * (1.0 - alpha) + rawFill * alpha
        emaSubjectFill = next
        return next
    }

    func heroBonus(for candidate: DirectorDetection, now: TimeInterval) -> Double {
        lock.lock()
        defer { lock.unlock() }
        guard now - lastTimestamp <= 4.5,
              let prevBox = lastHeroBounds,
              let prevDom = lastDomain else { return 1.0 }
        let inter = prevBox.intersection(candidate.boundingBox)
        let iou: Double
        if !inter.isNull && !inter.isEmpty {
            let ia = Double(inter.width * inter.height)
            let ua = Double(prevBox.width * prevBox.height + candidate.boundingBox.width * candidate.boundingBox.height) - ia
            iou = ua > 1e-6 ? ia / ua : 0.0
        } else {
            iou = 0.0
        }
        let dCenter = hypot(Double(prevBox.midX - candidate.boundingBox.midX),
                            Double(prevBox.midY - candidate.boundingBox.midY))
        if (iou >= 0.25 || dCenter <= 0.14) && (prevDom == candidate.domain || (prevDom == .human && candidate.domain == .face)) {
            return 1.24
        }
        return 1.0
    }

    /// Applies zoom dead-band (0.18x), state hysteresis, and dwell confirmation (0.55s or >= 4 consecutive frames)
    /// so zoom never flickers between zoom-in / no-zoom / zoom-out on live camera streams.
    func stabilizeZoom(
        proposedZoom: CGFloat,
        proposedState: DirectorZoomState,
        centerCropMax: CGFloat,
        now: TimeInterval
    ) -> (zoom: CGFloat, heldByDwell: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard now - lastTimestamp <= 4.5,
              let prevZoom = lastZoom,
              let prevState = lastZoomState else {
            pendingZoomState = nil
            pendingZoomTarget = nil
            pendingConsistentFrames = 0
            return (proposedZoom, false)
        }
        // 1. Dead-band: ignore sub-0.18x zoom fluctuations inside the same zoom family
        let sameFamily = (prevState == proposedState) || (prevState.isZoomInFamily && proposedState.isZoomInFamily)
        if sameFamily && abs(proposedZoom - prevZoom) < 0.18 {
            pendingZoomState = nil
            pendingZoomTarget = nil
            pendingConsistentFrames = 0
            if proposedState.isZoomInFamily {
                return (min(prevZoom, centerCropMax), false)
            }
            return (prevZoom, false)
        }
        // 2. Hysteresis & dwell confirmation before switching zoom state or jumping rungs
        let matchesPending = (pendingZoomState == proposedState) &&
            (pendingZoomTarget.map { abs($0 - proposedZoom) < 0.22 } ?? false)
        if matchesPending {
            pendingConsistentFrames += 1
        } else {
            pendingZoomState = proposedState
            pendingZoomTarget = proposedZoom
            pendingSinceTime = now
            pendingConsistentFrames = 1
        }
        let elapsed = now - pendingSinceTime
        let dwellSatisfied = (elapsed >= 0.55 && pendingConsistentFrames >= 2) || pendingConsistentFrames >= 5
        if !dwellSatisfied {
            let held = prevState.isZoomInFamily ? min(prevZoom, centerCropMax) : prevZoom
            return (held, true)
        }
        pendingZoomState = nil
        pendingZoomTarget = nil
        pendingConsistentFrames = 0
        return (proposedZoom, false)
    }

    func smoothDestination(
        proposedDest: CGPoint,
        anchor: CGPoint,
        role: DirectorPhotographicRole,
        now: TimeInterval
    ) -> CGPoint {
        lock.lock()
        defer { lock.unlock() }
        guard now - lastTimestamp <= 4.5,
              lastRole == role,
              let prevAnchor = lastAnchor,
              let prevDest = lastDest,
              hypot(Double(proposedDest.x - prevDest.x), Double(proposedDest.y - prevDest.y)) < 0.16 else {
            return proposedDest
        }
        let motionSpeed = hypot(Double(anchor.x - prevAnchor.x), Double(anchor.y - prevAnchor.y))
        // Adaptive low-pass: strong damping when stationary (0.35), instant response during fast sweep (1.0)
        let alpha = min(1.0, 0.35 + 0.65 * (motionSpeed / 0.07))
        return CGPoint(
            x: prevDest.x + CGFloat(alpha) * (proposedDest.x - prevDest.x),
            y: prevDest.y + CGFloat(alpha) * (proposedDest.y - prevDest.y)
        )
    }

    func commit(
        heroBounds: CGRect,
        domain: DirectorSubjectDomain,
        anchor: CGPoint,
        dest: CGPoint,
        role: DirectorPhotographicRole,
        zoom: CGFloat,
        zoomState: DirectorZoomState,
        now: TimeInterval
    ) {
        lock.lock()
        lastHeroBounds = heroBounds
        lastDomain = domain
        lastAnchor = anchor
        lastDest = dest
        lastRole = role
        lastZoom = zoom
        lastZoomState = zoomState
        lastTimestamp = now
        lock.unlock()
    }
}

/// 3D Handheld Camera Framing & Optical Zoom Director.
enum CameraFramingDirector {
    private static let forward = SIMD3<Double>(0, 0, -1)
    /// Post-zoom normalized screen margin inside `[0, 1]^2` enforced around optical center `(0.5, 0.5)`.
    static let centerCropSafetyMargin: Double = 0.025

    static func resetTemporalState() {
        DirectorTemporalState.shared.reset()
    }

    private static let peripheralEquipmentTokens: Set<String> = [
        "monitor", "keyboard", "laptop", "bàn phím", "màn hình"
    ]
    private static let plantConfusableFoodTokens: Set<String> = [
        "banana", "broccoli", "carrot", "apple", "orange", "chuối", "táo", "cam"
    ]
    private static let groundCoverTokens: Set<String> = [
        "grass", "forest", "tree", "palm tree", "thảm cỏ", "khu rừng", "tán cây", "cây cọ"
    ]
    private static let scenicFeatureTokens: Set<String> = [
        "waterfall", "mountain", "hill", "rainbow", "thác nước", "dãy núi", "đồi núi", "cầu vồng"
    ]

    private static let skyTokens: Set<String> = ["sky", "cloud", "sunset", "bầu trời", "mây", "hoàng hôn"]
    private static let groundTokens: Set<String> = [
        "ocean", "sea", "beach", "river", "lake", "grass", "road", "street", "mountain", "hill",
        "biển", "bãi biển", "sông", "hồ", "núi", "đường"
    ]
    private static let wideNatureTokens: Set<String> = [
        "mountain", "hill", "ocean", "sea", "beach", "river", "lake", "sky", "cloud", "sunset",
        "waterfall", "forest", "rainbow", "núi", "biển", "bầu trời", "mây", "hoàng hôn", "rừng"
    ]

    /// Classifies an English or Vietnamese label string into `DirectorSubjectDomain`.
    static func classifyDomain(label: String, isHumanCategory: Bool = false, isFaceCategory: Bool = false,
                               isAnimalCategory: Bool = false, isGeneralCategory: Bool = false) -> DirectorSubjectDomain {
        let l = label.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if l == "hot dog" { return .food }
        if l == "mouse" || l == "chuột máy tính" { return .object }
        if isFaceCategory { return .face }
        if isHumanCategory { return .human }
        if isAnimalCategory { return .animal }
        if l == "human face" || l == "khuôn mặt" || l == "face" { return .face }
        if l == "person" || l == "người" || l.hasPrefix("nhóm") { return .human }
        let animals: Set<String> = [
            "dog", "cat", "bird", "duck", "parrot", "horse", "sheep", "cow", "elephant", "bear",
            "zebra", "giraffe", "deer", "rabbit", "snake", "lizard", "frog", "turtle",
            "butterfly", "insect", "beetle", "fish", "animal",
            "chó", "mèo", "chim", "vịt", "vẹt", "ngựa", "bò", "hươu", "thỏ", "rắn", "ếch", "rùa",
            "bướm", "côn trùng", "bọ cánh cứng", "cá", "thú cưng", "động vật"
        ]
        if animals.contains(l) { return .animal }
        let pureFlowers: Set<String> = [
            "flower", "blossom", "rose", "sunflower", "tulip", "orchid", "bouquet",
            "succulent", "cactus", "mushroom", "leaf", "branch",
            "hoa", "bông hoa", "cụm hoa", "cành hoa", "lá cây", "hoa hồng", "hoa hướng dương",
            "sen đá", "xương rồng", "nấm"
        ]
        if pureFlowers.contains(l) { return .pureFlower }
        let potted: Set<String> = ["potted plant", "green plant", "chậu cây", "cây xanh"]
        if potted.contains(l) { return .pottedPlant }
        let wideNature: Set<String> = [
            "sky", "cloud", "sunset", "sun", "moon", "mountain", "hill", "sea", "ocean", "beach",
            "river", "lake", "waterfall", "rainbow", "forest", "grass", "tree", "palm tree",
            "rock", "cliff", "fireworks",
            "bầu trời", "mây", "hoàng hôn", "mặt trời", "núi", "biển", "bãi biển", "sông", "hồ",
            "thác nước", "rừng", "cây", "vách đá", "tảng đá", "pháo hoa"
        ]
        if wideNature.contains(l) { return .wideNature }
        let arch: Set<String> = [
            "building", "house", "skyscraper", "tower", "castle", "pagoda", "temple", "church", "cathedral",
            "bridge", "arch", "fountain", "monument", "sculpture", "statue",
            "window", "doorway", "balcony", "stairs", "street", "alley", "road", "street sign",
            "tòa nhà", "ngôi nhà", "nhà cao tầng", "tháp", "lâu đài", "chùa", "cây cầu", "đền chùa",
            "nhà thờ", "vòm cổng", "đài phun nước", "tượng đài", "điêu khắc", "bức tượng", "đường phố", "con hẻm"
        ]
        if arch.contains(l) { return .architecture }
        let food: Set<String> = [
            "food", "dish", "cake", "ice cream", "dessert", "fruit", "pizza", "burger", "noodle", "bread",
            "coffee", "cup", "mug", "tea", "cocktail", "drink", "glass", "wine glass", "bottle", "bowl", "plate", "teapot",
            "banana", "apple", "sandwich", "orange", "broccoli", "carrot", "hot dog", "donut",
            "món ăn", "đồ ăn", "bánh ngọt", "bánh pizza", "bánh mì", "bánh donut", "kem", "trái cây",
            "chuối", "táo", "quả táo", "quả cam", "cà phê", "cốc nước", "trà", "ly rượu", "chai nước", "bát đĩa", "đĩa", "ấm trà"
        ]
        if food.contains(l) { return .food }
        let vehicle: Set<String> = [
            "car", "motorcycle", "scooter", "bicycle", "bus", "truck", "train", "boat", "airplane",
            "ô tô", "xe máy", "xe tay ga", "xe đạp", "xe buýt", "xe tải", "tàu hỏa", "thuyền", "máy bay"
        ]
        if vehicle.contains(l) { return .vehicle }
        let bgSurface: Set<String> = ["table", "dining table", "bàn ăn"]
        if bgSurface.contains(l) { return .backgroundSurface }
        let furniture: Set<String> = [
            "chair", "sofa", "couch", "lamp", "chandelier", "bed", "bench",
            "ghế", "ghế sofa", "ghế dài", "đèn", "đèn chùm", "giường", "bàn"
        ]
        if furniture.contains(l) { return .furniture }
        if isGeneralCategory { return .wideNature }
        return .object
    }

    static func localizedName(for label: String) -> String {
        let map: [String: String] = [
            "person": "Người", "human face": "Khuôn mặt",
            "dog": "Chú chó", "cat": "Chú mèo", "bird": "Chim", "duck": "Chú vịt", "parrot": "Chú vẹt",
            "horse": "Ngựa", "cow": "Con bò", "sheep": "Con cừu", "elephant": "Voi", "bear": "Gấu",
            "zebra": "Ngựa vằn", "giraffe": "Hươu cao cổ",
            "deer": "Chú hươu", "rabbit": "Chú thỏ", "snake": "Con rắn", "lizard": "Thằn lằn",
            "frog": "Chú ếch", "turtle": "Con rùa", "butterfly": "Bướm", "insect": "Côn trùng",
            "beetle": "Bọ cánh cứng", "fish": "Cá", "animal": "Động vật",
            "flower": "Bông hoa", "blossom": "Cụm hoa", "rose": "Hoa hồng",
            "sunflower": "Hoa hướng dương", "tulip": "Hoa tulip", "bouquet": "Bó hoa",
            "succulent": "Sen đá", "mushroom": "Cây nấm",
            "leaf": "Chiếc lá", "green plant": "Cây xanh", "potted plant": "Chậu cây",
            "tree": "Tán cây", "palm tree": "Cây cọ", "branch": "Cành cây", "forest": "Khu rừng",
            "grass": "Thảm cỏ", "cactus": "Xương rồng", "rock": "Tảng đá", "cliff": "Vách đá",
            "sky": "Bầu trời", "cloud": "Mây trời", "sunset": "Hoàng hôn", "sun": "Mặt trời",
            "moon": "Mặt trăng", "mountain": "Dãy núi", "hill": "Đồi núi", "sea": "Mặt biển",
            "ocean": "Đại dương", "beach": "Bãi biển", "river": "Dòng sông", "lake": "Mặt hồ",
            "waterfall": "Thác nước", "rainbow": "Cầu vồng", "fireworks": "Pháo hoa",
            "building": "Tòa nhà", "house": "Ngôi nhà", "skyscraper": "Nhà cao tầng",
            "tower": "Tòa tháp", "castle": "Lâu đài", "pagoda": "Ngôi chùa", "temple": "Đền chùa",
            "church": "Nhà thờ", "cathedral": "Thánh đường", "bridge": "Cây cầu", "arch": "Vòm kiến trúc",
            "fountain": "Đài phun nước", "monument": "Tượng đài", "sculpture": "Tác phẩm điêu khắc",
            "window": "Cửa sổ", "doorway": "Khung cửa", "balcony": "Ban công", "stairs": "Cầu thang",
            "street": "Đường phố", "alley": "Con hẻm", "road": "Con đường", "street sign": "Biển báo", "stop sign": "Biển báo Stop",
            "food": "Món ăn", "dish": "Đĩa thức ăn", "cake": "Bánh ngọt", "ice cream": "Kem",
            "dessert": "Tráng miệng", "fruit": "Trái cây", "pizza": "Bánh pizza", "burger": "Burger",
            "noodle": "Mì/Phở", "bread": "Bánh mì", "coffee": "Ly cà phê", "cup": "Chiếc cốc",
            "mug": "Cốc sứ", "tea": "Ly trà", "cocktail": "Ly cocktail", "drink": "Đồ uống",
            "glass": "Ly thủy tinh", "wine glass": "Ly rượu", "bottle": "Chai nước", "bowl": "Bát", "plate": "Đĩa",
            "teapot": "Ấm trà", "sandwich": "Bánh mì kẹp", "hot dog": "Hot dog", "donut": "Bánh donut", "banana": "Chuối", "apple": "Quả táo", "orange": "Quả cam",
            "car": "Ô tô", "motorcycle": "Xe máy", "scooter": "Xe tay ga", "bicycle": "Xe đạp",
            "bus": "Xe buýt", "truck": "Xe tải", "train": "Tàu hỏa", "boat": "Con thuyền", "airplane": "Máy bay",
            "kite": "Cánh diều", "surfboard": "Ván lướt sóng", "skis": "Ván trượt tuyết", "baseball bat": "Gậy bóng chày", "tennis racket": "Vợt tennis",
            "helmet": "Mũ bảo hiểm",
            "laptop": "Laptop", "monitor": "Màn hình", "tv": "Màn hình TV", "keyboard": "Bàn phím",
            "mouse": "Chuột máy tính", "smartphone": "Điện thoại", "cell phone": "Điện thoại", "camera": "Máy ảnh",
            "headphones": "Tai nghe", "speaker": "Loa", "watch": "Đồng hồ đeo tay",
            "eyeglasses": "Kính mắt", "sunglasses": "Kính râm", "perfume": "Nước hoa", "ring": "Chiếc nhẫn",
            "book": "Cuốn sách", "lamp": "Đèn bàn", "chandelier": "Đèn chùm", "candle": "Ngọn nến",
            "lantern": "Đèn lồng", "vase": "Bình hoa", "clock": "Đồng hồ", "mirror": "Chiếc gương",
            "chair": "Chiếc ghế", "sofa": "Ghế sofa", "couch": "Ghế sofa", "bench": "Ghế dài",
            "table": "Mặt bàn", "bag": "Túi xách",
            "handbag": "Túi cầm tay", "backpack": "Ba lô", "shoe": "Giày", "sneaker": "Giày thể thao",
            "hat": "Mũ", "umbrella": "Chiếc ô", "statue": "Bức tượng", "toy": "Đồ chơi",
            "figurine": "Mô hình", "guitar": "Đàn guitar", "barrel": "Thùng gỗ",
            "box": "Chiếc hộp", "package": "Gói đồ",
        ]
        let key = label.lowercased()
        return map[key] ?? label
    }

    private struct RankedCandidate {
        let det: DirectorDetection
        let depth: Double
        let dAim: Double
        let hasFace: Bool
        let isCornerHeadless: Bool
        let isEdgeSliver: Bool
        let isSuppressedFood: Bool
        let heroScore: Double
    }

    private struct SharpCluster {
        let bounds: CGRect
        let center: CGPoint
        let meanDepth: Double
        let meanSharpness: Double
        let meanContrast: Double
        let area: Double
        let score: Double
    }

    private struct FramingCandidate {
        let destG: CGPoint
        let zoom: CGFloat
        let style: DirectorCompositionStyle
        let aim: CGPoint
        let rotation: simd_quatd
        let futureCalib: TrackingCalibration
        let cropBox: CGRect
        let isBaseline: Bool
    }

    /// Explicit comfort fill band (`[minFill, maxFill]`) and `idealFill` for each subject type.
    struct SubjectFillSpec {
        let minFill: Double
        let idealFill: Double
        let maxFill: Double
        let isWideContextual: Bool
    }

    static func fillSpec(
        for role: DirectorPhotographicRole,
        isFaceOnlyHero: Bool,
        isMinimalist: Bool,
        isWaistUpPortrait: Bool = false
    ) -> SubjectFillSpec {
        if role == .portrait && isFaceOnlyHero {
            // Face-only close-up box (head without torso): face height should fill 20%-40% of frame height (ideal 28%)
            return SubjectFillSpec(minFill: 0.20, idealFill: 0.28, maxFill: 0.40, isWideContextual: false)
        }
        switch role {
        case .portrait:
            if isWaistUpPortrait {
                // Half-body / waist-up portrait: comfortable height 52%-86%, ideal 64%
                return SubjectFillSpec(minFill: 0.52, idealFill: 0.64, maxFill: 0.86, isWideContextual: false)
            }
            // Full-body solo portrait: comfortable height 50%-84%, ideal 62% (triggers clean zoom when <= 49%)
            return SubjectFillSpec(minFill: 0.50, idealFill: 0.62, maxFill: 0.84, isWideContextual: false)
        case .environmentalPortrait:
            // Person in grand landscape/landmark: height fill 34%-64%, ideal 46%
            return SubjectFillSpec(minFill: 0.34, idealFill: 0.46, maxFill: 0.64, isWideContextual: false)
        case .group:
            // Multi-person group: comfortable union span 48%-84%, ideal 60% (preserving all members + margin)
            return SubjectFillSpec(minFill: 0.48, idealFill: 0.60, maxFill: 0.84, isWideContextual: false)
        case .animal:
            // Pet / wildlife: effective area-balanced fill 44%-78%, ideal 56%
            return SubjectFillSpec(minFill: 0.44, idealFill: 0.56, maxFill: 0.78, isWideContextual: false)
        case .flower:
            // Blossom / botanical close-up: effective fill 40%-76%, ideal 52%
            return SubjectFillSpec(minFill: 0.40, idealFill: 0.52, maxFill: 0.76, isWideContextual: false)
        case .food:
            // Dish / drink / tabletop: effective fill 42%-86%, ideal 54%
            return SubjectFillSpec(minFill: 0.42, idealFill: 0.54, maxFill: 0.86, isWideContextual: false)
        case .object, .vehicle:
            if isMinimalist {
                return SubjectFillSpec(minFill: 0.30, idealFill: 0.42, maxFill: 0.72, isWideContextual: false)
            }
            // Foreground object or vehicle: effective fill 40%-78%, ideal 52%
            return SubjectFillSpec(minFill: 0.40, idealFill: 0.52, maxFill: 0.78, isWideContextual: false)
        case .architecture:
            return SubjectFillSpec(minFill: 0.46, idealFill: 0.62, maxFill: 0.88, isWideContextual: false)
        case .street:
            return SubjectFillSpec(minFill: 0.40, idealFill: 0.54, maxFill: 0.84, isWideContextual: false)
        case .foliage, .aperture, .indoorRoom, .skyLandscape, .scene:
            return SubjectFillSpec(minFill: 0.50, idealFill: 0.75, maxFill: 0.96, isWideContextual: true)
        }
    }

    static func measureSubjectFill(
        box: CGRect,
        role: DirectorPhotographicRole,
        isFaceOnlyHero: Bool,
        frameAspect: Double = 0.75
    ) -> Double {
        let bw = max(0.012, Double(box.width))
        let bh = max(0.012, Double(box.height))
        let bArea = bw * bh
        let sqrtA = sqrt(bArea)
        if role == .portrait {
            if isFaceOnlyHero { return bh }
            // In wide landscape frames (16:9 / 3:2), blend a small area factor so tall-narrow full-body subjects aren't misread as 100% oversized
            return frameAspect > 1.18 ? (0.82 * bh + 0.18 * sqrtA) : bh
        }
        switch role {
        case .portrait, .environmentalPortrait:
            return max(bh, 0.72 * sqrtA + 0.32 * bw)
        case .group:
            return 0.55 * max(bw, bh * 0.90) + 0.45 * sqrtA
        case .animal:
            return 0.42 * max(bw, bh) + 0.58 * sqrtA
        case .flower, .food, .object, .vehicle:
            return 0.42 * max(bw, bh) + 0.58 * sqrtA
        case .architecture, .street:
            return 0.50 * max(bw, bh) + 0.50 * sqrtA
        case .foliage, .aperture, .indoorRoom, .skyLandscape, .scene:
            return max(bw, bh)
        }
    }

    private struct OpticalZoomSolution {
        let state: DirectorZoomState
        let reasonCode: ZoomReasonCode
        let recommendedZoom: CGFloat
        let idealZoomAfterPan: CGFloat
        let centerCropMaxZoom: CGFloat
        let requiresPanBeforeZoom: Bool
        let measuredFill: Double
        let spec: SubjectFillSpec
        let trace: ZoomDecisionTrace
    }

    /// Exact center-crop visible frame around `(0.5, 0.5)` at `targetZoom` relative to `currentZoom`.
    static func centerCropFrame(currentZoom: CGFloat, targetZoom: CGFloat) -> CGRect {
        let cur = max(0.5, Double(currentZoom))
        let tgt = max(0.5, Double(targetZoom))
        if tgt > cur + 0.01 {
            let rel = tgt / cur
            let span = min(1.0, 1.0 / rel)
            let origin = 0.5 - span * 0.5
            return CGRect(x: origin, y: origin, width: span, height: span)
        } else if tgt < cur - 0.01 {
            let rel = tgt / cur
            let span = 1.0 / max(0.25, rel)
            let origin = 0.5 - span * 0.5
            return CGRect(x: origin, y: origin, width: span, height: span)
        }
        return CGRect(x: 0, y: 0, width: 1, height: 1)
    }

    /// Computes exact maximum zoom around `(0.5, 0.5)` that keeps `subjectBox + margin` inside `[0, 1]^2`.
    static func computeCenterCropMaxZoom(
        subjectBox: CGRect,
        currentZoom: CGFloat,
        qualityCeiling: CGFloat,
        margin: Double = centerCropSafetyMargin
    ) -> CGFloat {
        let dLeft = 0.5 - Double(subjectBox.minX)
        let dRight = Double(subjectBox.maxX) - 0.5
        let dTop = 0.5 - Double(subjectBox.minY)
        let dBot = Double(subjectBox.maxY) - 0.5
        let dEdge = max(0.05, max(dLeft, max(dRight, max(dTop, dBot))))
        let maxRel = (0.5 - margin) / dEdge
        if maxRel <= 1.0 {
            return currentZoom
        }
        let rawMax = Double(currentZoom) * maxRel
        // Floor to 0.1x so rounded zoom NEVER exceeds the exact geometric boundary by even 0.01x
        let floored = floor(rawMax * 10.0 + 1e-6) / 10.0
        return max(currentZoom, min(qualityCeiling, CGFloat(floored)))
    }

    private static func snapZoomToLensRungs(
        rawZoom: CGFloat,
        minZoom: CGFloat,
        maxAllowed: CGFloat,
        opticalSwitchovers: [CGFloat],
        mustNotExceedCeiling: Bool
    ) -> CGFloat {
        let clamped = max(minZoom, min(maxAllowed, rawZoom))
        let sortedOptical = opticalSwitchovers.filter { $0 >= minZoom - 0.02 && $0 <= maxAllowed + 0.01 }.sorted()
        // 1) Snap to physical optical switchover points (0.5x, 1.0x, 2.0x, 3.0x, 5.0x) within 10%
        for opt in sortedOptical {
            if mustNotExceedCeiling && opt > maxAllowed + 1e-4 { continue }
            if abs(clamped - opt) <= opt * 0.10 {
                return opt
            }
        }
        // 2) Snap to lossless sensor-crop & photographic focal rungs (1.2x..5.0x) within 6.5%
        for prime in [CGFloat(1.2), 1.5, 2.0, 2.5, 3.0, 3.5, 4.0, 4.5, 5.0] {
            guard prime >= minZoom - 0.01 && prime <= maxAllowed + 1e-4 else { continue }
            if abs(clamped - prime) <= prime * 0.065 {
                return prime
            }
        }
        if mustNotExceedCeiling {
            let stepped = CGFloat(floor(Double(clamped) * 10.0 + 1e-6) / 10.0)
            return max(minZoom, min(maxAllowed, stepped))
        }
        let rounded = CGFloat((Double(clamped) * 10.0).rounded() / 10.0)
        return max(minZoom, min(maxAllowed, rounded))
    }

    /// Mean normalized edge sharpness inside `rect` on the 64x64 raster (used to reject blurry background decoys).
    private static func meanEdgeSharpness(in rect: CGRect, raster: CompositionRaster) -> Double {
        guard raster.side > 0, raster.edges.count == raster.side * raster.side else { return 0.5 }
        let s = raster.side
        let x0 = max(0, min(s - 1, Int(Double(rect.minX) * Double(s))))
        let x1 = max(x0 + 1, min(s, Int(ceil(Double(rect.maxX) * Double(s)))))
        let y0 = max(0, min(s - 1, Int(Double(rect.minY) * Double(s))))
        let y1 = max(y0 + 1, min(s, Int(ceil(Double(rect.maxY) * Double(s)))))
        var sum = 0.0
        var count = 0
        for y in y0..<y1 {
            let row = y * s
            for x in x0..<x1 {
                sum += raster.edges[row + x]
                count += 1
            }
        }
        return count > 0 ? sum / Double(count) : 0.0
    }

    /// Collects non-hero secondary detections and incidentals that act as visual distractors ("rác") outside the hero.
    private static func extractDistractorBoxes(
        fused: [DirectorDetection],
        incidentalBounds: [CGRect],
        heroBox: CGRect,
        protectedBoxes: [CGRect]
    ) -> [CGRect] {
        var distractors: [CGRect] = []
        let heroExpanded = heroBox.insetBy(dx: -0.02, dy: -0.02)
        for d in fused {
            if d.isAttentionOnly || d.domain == .wideNature || d.domain == .backgroundSurface { continue }
            guard d.confidence >= 0.20, d.area >= 0.004, d.area <= 0.62 else { continue }
            let box = d.boundingBox
            if rectIoU(box, heroBox) >= 0.30 || rectContainment(box, inside: heroExpanded) >= 0.58 { continue }
            if protectedBoxes.contains(where: { rectIoU(box, $0) >= 0.30 || rectContainment(box, inside: $0) >= 0.58 }) {
                continue
            }
            if !distractors.contains(where: { rectIoU($0, box) >= 0.55 }) {
                distractors.append(box)
            }
        }
        for inc in incidentalBounds {
            let area = Double(max(0, inc.width) * max(0, inc.height))
            guard area >= 0.004, area <= 0.60 else { continue }
            if rectIoU(inc, heroBox) >= 0.30 || rectContainment(inc, inside: heroExpanded) >= 0.58 { continue }
            if !distractors.contains(where: { rectIoU($0, inc) >= 0.50 }) {
                distractors.append(inc)
            }
        }
        return distractors
    }

    /// Evaluates visual clutter, dead background void, and border-sliced distractors inside a simulated post-alignment viewport `vp`.
    private static func evaluateViewportClutter(
        viewport vp: CGRect,
        heroBox: CGRect,
        distractors: [CGRect],
        raster: CompositionRaster,
        sceneHints: CompositionSceneHints
    ) -> (clutterScore: Double, partialEdgeCuts: Int, deadVoidFraction: Double) {
        let vpArea = Double(max(1e-5, vp.width * vp.height))
        var distractorWeightedArea = 0.0
        var partialCuts = 0
        for d in distractors {
            let inter = d.intersection(vp)
            guard !inter.isNull, !inter.isEmpty else { continue }
            let dArea = Double(max(1e-6, d.width * d.height))
            let iArea = Double(inter.width * inter.height)
            let visInVP = iArea / dArea
            // Secondary object awkwardly sliced right across the viewport edge (ignore tiny <14% dust corners)
            if visInVP > 0.14 && visInVP < 0.80 {
                partialCuts += 1
            }
            // Project distractor into viewport coordinates to measure peripheral prominence
            let relCx = Double((inter.midX - vp.minX) / max(1e-4, vp.width))
            let relCy = Double((inter.midY - vp.minY) / max(1e-4, vp.height))
            let edgeDist = min(relCx, min(1.0 - relCx, min(relCy, 1.0 - relCy)))
            let edgeMultiplier = edgeDist < 0.16 ? 1.45 : 1.0
            distractorWeightedArea += (iArea / vpArea) * edgeMultiplier
        }

        // Raster-based peripheral attention / edge clutter and empty monochrome void outside hero
        var rasterClutter = 0.0
        var deadVoidFraction = 0.0
        if raster.side >= 8, raster.attention.count == raster.side * raster.side,
           raster.edges.count == raster.side * raster.side {
            let s = raster.side
            let x0 = max(0, min(s - 1, Int(Double(vp.minX) * Double(s))))
            let x1 = max(x0 + 1, min(s, Int(ceil(Double(vp.maxX) * Double(s)))))
            let y0 = max(0, min(s - 1, Int(Double(vp.minY) * Double(s))))
            let y1 = max(y0 + 1, min(s, Int(ceil(Double(vp.maxY) * Double(s)))))
            let heroPad = heroBox.insetBy(dx: -0.035, dy: -0.035)
            let hasClutterMap = sceneHints.clutterMap.count == s * s
            var bgCount = 0
            var bgClutterSum = 0.0
            var bgVoidCount = 0
            for y in y0..<y1 {
                let py = (Double(y) + 0.5) / Double(s)
                let row = y * s
                for x in x0..<x1 {
                    let px = (Double(x) + 0.5) / Double(s)
                    if heroPad.contains(CGPoint(x: px, y: py)) { continue }
                    let idx = row + x
                    let att = raster.attention[idx]
                    let edg = raster.edges[idx]
                    let lum = raster.luminance.count == s * s ? raster.luminance[idx] : 0.45
                    let hintClut = hasClutterMap ? sceneHints.clutterMap[idx] : 0.0
                    let localClut = max(hintClut, 0.55 * att + 0.45 * min(1.0, edg * 1.4))
                    bgClutterSum += localClut
                    bgCount += 1
                    // Empty dead margin: dark night void (<0.12), flat bright sky/wall (>0.78 low edge), or low-detail empty expanse
                    if (lum < 0.12 && edg < 0.06) || (edg < 0.045 && att < 0.14) {
                        bgVoidCount += 1
                    }
                }
            }
            if bgCount > 0 {
                rasterClutter = bgClutterSum / Double(bgCount)
                deadVoidFraction = Double(bgVoidCount) / Double(max(1, (x1 - x0) * (y1 - y0)))
            }
        }

        // Remaining directional border clutter from SigLIP/structural edge avoidance
        let avoid = sceneHints.avoid
        let keepL = max(0.0, 1.0 - Double(vp.minX) / 0.28)
        let keepR = max(0.0, 1.0 - Double(1.0 - vp.maxX) / 0.28)
        let keepT = max(0.0, 1.0 - Double(vp.minY) / 0.28)
        let keepB = max(0.0, 1.0 - Double(1.0 - vp.maxY) / 0.28)
        let borderAvoidRemaining = (avoid.left * keepL + avoid.right * keepR + avoid.top * keepT + avoid.bottom * keepB) * 0.25

        let combined = min(1.0, 0.46 * min(1.0, distractorWeightedArea * 2.2) + 0.36 * rasterClutter + 0.18 * min(1.0, borderAvoidRemaining))
        return (combined, partialCuts, deadVoidFraction)
    }

    /// Computes the optimal post-alignment viewport of size `(span, span)` inside `[0, 1]^2`
    /// around the hero's natural composed anchor, shifting away from one-sided border distractors
    /// while keeping the hero inside safe margins so pan + zoom collaborate to strip edge clutter!
    private static func simulatedPostAlignmentViewport(
        heroBox: CGRect,
        heroAnchor: CGPoint,
        role: DirectorPhotographicRole,
        portraitBustBox: CGRect?,
        relZoom: Double,
        distractors: [CGRect] = [],
        marginX: CGFloat = 0.05
    ) -> CGRect {
        let span = CGFloat(min(1.0, max(0.15, 1.0 / max(1.0, relZoom))))
        if span >= 0.995 {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let targetCx: CGFloat
        let targetCy: CGFloat
        if role == .portrait, let bust = portraitBustBox, Double(heroBox.height) * relZoom > 0.92 {
            targetCx = bust.midX
            targetCy = max(bust.minY + span * 0.40, bust.midY)
        } else if role == .portrait || role == .environmentalPortrait || role == .group {
            // Place eyes/upper-body slightly above center with comfortable headroom
            targetCx = heroBox.midX
            let eyeBasedCy = heroAnchor.y + span * 0.12
            let boxBasedCy = heroBox.midY
            targetCy = 0.45 * eyeBasedCy + 0.55 * boxBasedCy
        } else {
            targetCx = heroBox.midX
            targetCy = heroBox.midY
        }
        let centerVx0 = max(0.0, min(1.0 - span, targetCx - span * 0.5))
        let vy0 = max(0.0, min(1.0 - span, targetCy - span * 0.5))
        let centerVP = CGRect(x: centerVx0, y: vy0, width: span, height: span)
        guard !distractors.isEmpty else { return centerVP }

        // Test shifting viewport left/right within safe hero margins to push one-sided border clutter out of frame
        let padX = span * marginX
        let minSafeVx0 = max(0.0, heroBox.maxX - (span - padX))
        let maxSafeVx0 = min(1.0 - span, heroBox.minX - padX)
        guard maxSafeVx0 > minSafeVx0 + 0.02 else { return centerVP }

        let candidatesX: [CGFloat] = [centerVx0, minSafeVx0, maxSafeVx0]
        func distractorCost(for vp: CGRect) -> Double {
            var cost = 0.0
            for d in distractors {
                let inter = d.intersection(vp)
                guard !inter.isNull, !inter.isEmpty else { continue }
                cost += Double(inter.width * inter.height)
            }
            return cost
        }
        var bestVP = centerVP
        var bestCost = distractorCost(for: centerVP)
        for candX in candidatesX.dropFirst() {
            let candVP = CGRect(x: candX, y: vy0, width: span, height: span)
            let c = distractorCost(for: candVP)
            if c < bestCost - 0.008 {
                bestCost = c
                bestVP = candVP
            }
        }
        return bestVP
    }

    /// Projects a source-normalized rect into the `[0, 1]^2` coordinates of a simulated post-alignment viewport `vp`.
    private static func projectIntoViewport(_ rect: CGRect, viewport vp: CGRect) -> CGRect {
        let w = max(1e-5, vp.width)
        let h = max(1e-5, vp.height)
        return CGRect(
            x: (rect.minX - vp.minX) / w,
            y: (rect.minY - vp.minY) / h,
            width: rect.width / w,
            height: rect.height / h
        )
    }

    /// Multi-candidate post-alignment compositional zoom engine.
    /// Evaluates candidate zoom rungs from min to upscale-safe ceiling on the simulated POST-PAN viewport,
    /// balancing (1) subject/group safe margins, (2) ideal fill ratio, (3) clutter & distractor reduction,
    /// (4) zero awkward partial edge cuts, and (5) optical lens quality vs digital upscale penalty.
    private static func solveCompositionalZoom(
        heroBox: CGRect,
        heroAnchor: CGPoint,
        protectedBoxes: [CGRect],
        portraitBustBox: CGRect?,
        distractors: [CGRect],
        raster: CompositionRaster,
        sceneHints: CompositionSceneHints,
        role: DirectorPhotographicRole,
        isFaceOnlyHero: Bool,
        faceBounds: CGRect?,
        groupFaces: [CGRect] = [],
        isMinimalist: Bool,
        noClearSubject: Bool,
        isClutteredMultiObjectScene: Bool,
        frameAspect: Double,
        currentZoom: CGFloat,
        allowedZooms: [CGFloat],
        opticalZooms: [CGFloat]? = nil,
        upscaleThreshold: CGFloat? = nil,
        smoothedFillOverride: Double? = nil,
        heroConfidence: Double = 0.72
    ) -> OpticalZoomSolution {
        let bw = Double(heroBox.width)
        let bh = Double(heroBox.height)
        let bArea = bw * bh
        let isWaistUpPortrait = (role == .portrait && !isFaceOnlyHero && heroBox.maxY >= 0.94 && (faceBounds != nil || bh >= 0.56))
        let spec = fillSpec(for: role, isFaceOnlyHero: isFaceOnlyHero, isMinimalist: isMinimalist, isWaistUpPortrait: isWaistUpPortrait)
        let rawMeasured = measureSubjectFill(box: heroBox, role: role, isFaceOnlyHero: isFaceOnlyHero, frameAspect: frameAspect)
        let measured = smoothedFillOverride ?? rawMeasured

        let minHW = allowedZooms.min() ?? 1.0
        let autoFloorZoom = max(1.0, minHW)
        let maxHW = max(currentZoom, allowedZooms.max() ?? 5.0)
        let effectiveOptical = (opticalZooms?.isEmpty == false) ? opticalZooms! : allowedZooms.filter { $0 <= 5.0 }
        let autoOptical = effectiveOptical.filter { $0 >= 1.0 }
        let maxOptical = effectiveOptical.max() ?? 1.0
        let hardwareUpscaleCap = upscaleThreshold.map { max(maxOptical, $0) } ?? max(2.6, maxOptical * 1.45)
        // Full 1.0x - 5.0x AI Compose zoom ceiling bounded by hardware capability; optical fidelity
        // is weighted smoothly in `opticalQualityPenalty` instead of truncating distant shots at 2.4x/4.0x.
        let qualityCeiling = min(maxHW, 5.0)

        let fullFrame = CGRect(x: 0, y: 0, width: 1, height: 1)
        let baseClutter = evaluateViewportClutter(
            viewport: fullFrame,
            heroBox: heroBox,
            distractors: distractors,
            raster: raster,
            sceneHints: sceneHints
        )

        func makeTrace(
            state: DirectorZoomState,
            reason: ZoomReasonCode,
            immediateZoom: CGFloat,
            postPanZoom: CGFloat,
            cMax: CGFloat,
            projFill: Double,
            clutterAfter: Double,
            cutsAfter: Int,
            baseScore: Double,
            bestScore: Double,
            predictedFrame: CGRect,
            candidates: [ZoomCandidateTrace]
        ) -> ZoomDecisionTrace {
            ZoomDecisionTrace(
                state: state,
                reasonCode: reason,
                subjectFill: measured,
                projectedFill: projFill,
                idealFill: spec.idealFill,
                clutterBefore: baseClutter.clutterScore,
                clutterAfter: clutterAfter,
                clutterRemoved: max(-1.0, baseClutter.clutterScore - clutterAfter),
                distractorBoxes: distractors,
                partialEdgeCutsBefore: baseClutter.partialEdgeCuts,
                partialEdgeCutsAfter: cutsAfter,
                baselineScore: baseScore,
                bestScore: bestScore,
                scoreGain: bestScore - baseScore,
                immediateSafeZoom: immediateZoom,
                postPanZoom: postPanZoom,
                centerCropMaxZoom: cMax,
                upscaleCeiling: qualityCeiling,
                predictedPostZoomFrame: predictedFrame,
                candidates: candidates
            )
        }

        // STATE 1: NO CLEAR SUBJECT OR WIDE CONTEXTUAL SCENE
        if noClearSubject || spec.isWideContextual {
            if currentZoom > 1.14 {
                let targetOut = max(1.0, minHW)
                let trace = makeTrace(
                    state: .zoomOut, reason: .zoomOutWideScene,
                    immediateZoom: targetOut, postPanZoom: targetOut, cMax: targetOut,
                    projFill: measured * Double(targetOut / currentZoom),
                    clutterAfter: baseClutter.clutterScore, cutsAfter: baseClutter.partialEdgeCuts,
                    baseScore: 0.5, bestScore: 0.8, predictedFrame: fullFrame, candidates: []
                )
                return OpticalZoomSolution(
                    state: .zoomOut, reasonCode: .zoomOutWideScene,
                    recommendedZoom: targetOut, idealZoomAfterPan: targetOut, centerCropMaxZoom: targetOut,
                    requiresPanBeforeZoom: false, measuredFill: measured, spec: spec, trace: trace
                )
            }
            let st: DirectorZoomState = (noClearSubject || role == .skyLandscape || role == .scene || role == .foliage) ? .noSubject : .noZoomNeeded
            let rsn: ZoomReasonCode = noClearSubject ? .noZoomNoClearSubject : .noZoomWideLandscape
            let trace = makeTrace(
                state: st, reason: rsn,
                immediateZoom: currentZoom, postPanZoom: currentZoom, cMax: currentZoom,
                projFill: measured,
                clutterAfter: baseClutter.clutterScore, cutsAfter: baseClutter.partialEdgeCuts,
                baseScore: 1.0, bestScore: 1.0, predictedFrame: fullFrame, candidates: []
            )
            return OpticalZoomSolution(
                state: st, reasonCode: rsn,
                recommendedZoom: currentZoom, idealZoomAfterPan: currentZoom, centerCropMaxZoom: currentZoom,
                requiresPanBeforeZoom: false, measuredFill: measured, spec: spec, trace: trace
            )
        }

        // STATE 2: DENSE MULTI-OBJECT CLUTTERED SCENE WITHOUT SINGLE ISOLATED FOCAL SUBJECT
        if isClutteredMultiObjectScene {
            let cMax = computeCenterCropMaxZoom(subjectBox: heroBox, currentZoom: currentZoom, qualityCeiling: qualityCeiling)
            let trace = makeTrace(
                state: .noZoomNeeded, reason: .noZoomClutteredScene,
                immediateZoom: currentZoom, postPanZoom: currentZoom, cMax: cMax,
                projFill: measured,
                clutterAfter: baseClutter.clutterScore, cutsAfter: baseClutter.partialEdgeCuts,
                baseScore: 0.85, bestScore: 0.85, predictedFrame: fullFrame, candidates: []
            )
            return OpticalZoomSolution(
                state: .noZoomNeeded, reasonCode: .noZoomClutteredScene,
                recommendedZoom: currentZoom, idealZoomAfterPan: currentZoom, centerCropMaxZoom: cMax,
                requiresPanBeforeZoom: false, measuredFill: measured, spec: spec, trace: trace
            )
        }

        // STATE 3: ZOOM OUT (GENUINELY SEVERELY CLIPPED OR OVERSIZED SUBJECT — ZERO FALSE POSITIVES ON CLEAN PORTRAITS!)
        let isWellFramedWaistUp: Bool = {
            guard role == .portrait, currentZoom <= 1.14, let fb = faceBounds else { return false }
            guard heroBox.minY >= 0.018 || fb.minY >= 0.042 else { return false }
            // Never mark a person whose head/torso is chopped off horizontally on a side border as well-framed
            if (heroBox.minX <= 0.010 || heroBox.maxX >= 0.990) && bw >= 0.72 && fb.minX <= 0.05 { return false }
            return Double(fb.height) <= 0.40 && fb.minY >= 0.032 && fb.minX >= 0.015 && fb.maxX <= 0.985
        }()
        // Tall-narrow full-body person in wide landscape (e.g. 16:9 skier filling 25% width cleanly) is NOT oversized!
        let isTallNarrowLandscapeFullBody: Bool = (role == .portrait || role == .environmentalPortrait) &&
            frameAspect > 1.18 && bw <= 0.42 && bArea <= 0.36 &&
            (faceBounds.map { $0.minY >= 0.012 && Double($0.height) <= 0.30 } ?? true)
        // Cozy waist-up group portrait where ALL detected faces sit cleanly inside the frame with comfortable headroom
        let allGroupFacesClean: Bool = role == .group && !groupFaces.isEmpty && currentZoom <= 1.14 &&
            groupFaces.allSatisfy { fb in
                fb.minY >= 0.045 && fb.minX >= 0.06 && fb.maxX <= 0.94 && Double(fb.height) <= 0.38
            }

        let topFaceClipped: Bool = {
            guard (role == .portrait || role == .group), !isWellFramedWaistUp, !isTallNarrowLandscapeFullBody, !allGroupFacesClean else { return false }
            if let fb = faceBounds, role == .portrait {
                return (heroBox.minY <= 0.012 && fb.minY <= 0.030 && (bArea >= 0.44 || bh >= 0.74)) ||
                    Double(fb.height) > 0.42 || fb.minY <= 0.010
            }
            return (heroBox.minY <= 0.012 && (bArea >= 0.46 || bh >= 0.76)) ||
                (isFaceOnlyHero && bh > 0.40) ||
                (isFaceOnlyHero && heroBox.minY <= 0.020 && bh >= 0.32)
        }()
        // Horizontal body/head slicing at left/right frame edge (e.g. headless reclining person in 16:9 or half-cut cat in 4:3;
        // avoids false triggers on narrow vertical 9:16 portraits where knees/shoulders naturally touch both side walls!)
        let sideBodyClipped: Bool = {
            guard !isWellFramedWaistUp, !isTallNarrowLandscapeFullBody, !allGroupFacesClean else { return false }
            guard role == .portrait || role == .group || role == .animal || role == .vehicle else { return false }
            let touchesL = heroBox.minX <= 0.010
            let touchesR = heroBox.maxX >= 0.990
            if let fb = faceBounds, (fb.minX <= 0.010 || fb.maxX >= 0.990) { return true }
            if role == .portrait || role == .group {
                // In narrow vertical portrait frames, spanning left-to-right across the lower half is natural, not side-amputation
                if frameAspect < 0.92 && touchesL && touchesR && bh < 0.78 { return false }
                return (touchesL || touchesR) && bw >= 0.70 && bh >= 0.55 && bArea >= 0.40
            }
            return (touchesL || touchesR) && bw >= 0.68 && bArea >= 0.36
        }()
        let animalOrObjectClipped: Bool = {
            guard role == .animal || role == .object || role == .flower || role == .vehicle else { return false }
            let topTight = heroBox.minY <= 0.012 && bh >= 0.84 && bArea >= 0.42
            let sideTight = (heroBox.minX <= 0.010 || heroBox.maxX >= 0.990) && bw >= 0.80 && bh >= 0.54 && bArea >= 0.44
            let bothLR = heroBox.minX <= 0.012 && heroBox.maxX >= 0.988 && bw >= 0.92 && bArea >= 0.52
            return topTight || sideTight || bothLR
        }()
        let archCramped = role == .architecture &&
            ((heroBox.minY <= 0.012 && heroBox.maxY >= 0.988 && bw >= 0.76) || (bw >= 0.88 && bh >= 0.86))
        let groupCramped = role == .group && !allGroupFacesClean &&
            ((heroBox.minY <= 0.012 && (bArea >= 0.50 || bh >= 0.76)) ||
             (heroBox.minX <= 0.008 && heroBox.maxX >= 0.992 && bh >= 0.78 && bArea >= 0.68))

        let isSeverelyClipped = topFaceClipped || sideBodyClipped || animalOrObjectClipped || archCramped || groupCramped
        let isOversized = !isWellFramedWaistUp && !isTallNarrowLandscapeFullBody && !allGroupFacesClean && role != .food &&
            measured > spec.maxFill && bArea >= 0.48

        if isSeverelyClipped || isOversized {
            // Hard rule: Auto-zoom MUST NEVER automatically drop below 1.0x (Ultra-Wide 0.5x is manual-only).
            // If currently zoomed in (> 1.14x), zoom back out cleanly toward 1.0x; if already at 1.0x,
            // stay at 1.0x and keep `state = .zoomOut` so the guidance instructs the user to step back or pick 0.5x manually.
            let targetOut: CGFloat
            if currentZoom > 1.14 {
                let comfortableFill = spec.minFill + 0.35 * (spec.idealFill - spec.minFill)
                let scaleBack = CGFloat(comfortableFill / max(0.32, measured))
                let rawOut = min(currentZoom - 0.20, currentZoom * scaleBack)
                targetOut = snapZoomToLensRungs(
                    rawZoom: max(autoFloorZoom, rawOut),
                    minZoom: autoFloorZoom,
                    maxAllowed: max(autoFloorZoom, currentZoom - 0.15),
                    opticalSwitchovers: autoOptical,
                    mustNotExceedCeiling: false
                )
            } else {
                targetOut = max(autoFloorZoom, currentZoom)
            }
            let rsn: ZoomReasonCode = isSeverelyClipped ? .zoomOutBorderClipped : .zoomOutOversized
            let trace = makeTrace(
                state: .zoomOut, reason: rsn,
                immediateZoom: targetOut, postPanZoom: targetOut, cMax: targetOut,
                projFill: measured * Double(targetOut / max(0.5, currentZoom)),
                clutterAfter: baseClutter.clutterScore, cutsAfter: baseClutter.partialEdgeCuts,
                baseScore: 0.35, bestScore: 0.82, predictedFrame: fullFrame, candidates: []
            )
            return OpticalZoomSolution(
                state: .zoomOut, reasonCode: rsn,
                recommendedZoom: targetOut, idealZoomAfterPan: targetOut, centerCropMaxZoom: targetOut,
                requiresPanBeforeZoom: false, measuredFill: measured, spec: spec, trace: trace
            )
        }

        // STATE 4: MULTI-CANDIDATE POST-ALIGNMENT COMPOSITIONAL ZOOM OPTIMIZATION (1.0x - 5.0x)
        var candidateZooms: [CGFloat] = [currentZoom]
        let fineSteps: [CGFloat] = [1.2, 1.3, 1.4, 1.5, 1.7, 1.8, 2.0, 2.2, 2.5, 2.8, 3.0, 3.2, 3.5, 4.0, 4.5, 5.0]
        for z in (effectiveOptical + fineSteps) {
            guard z > currentZoom + 0.08 && z <= qualityCeiling + 0.01 else { continue }
            let clampedZ = min(qualityCeiling, z)
            if !candidateZooms.contains(where: { abs($0 - clampedZ) < 0.05 }) {
                candidateZooms.append(clampedZ)
            }
        }
        candidateZooms.sort()

        let marginX: CGFloat = (role == .group) ? 0.055 : 0.050
        let marginY: CGFloat = (role == .portrait && isWaistUpPortrait) ? 0.045 : 0.050

        func fillUtility(_ f: Double) -> Double {
            // Flat-top plateau around idealFill..idealFill+0.10 (capped safely below maxFill) so a clean zoom
            // that strips border clutter isn't artificially penalized for landing slightly above idealFill.
            let lo = spec.idealFill - 0.03
            let hi = min(spec.maxFill - 0.08, spec.idealFill + 0.10)
            if f >= lo && f <= hi { return 1.0 }
            if f < lo {
                let err = lo - f
                return exp(-(err * err) / (2.0 * 0.22 * 0.22))
            } else {
                let err = f - hi
                return exp(-(err * err) / (2.0 * 0.16 * 0.16))
            }
        }

        func opticalQualityPenalty(for z: CGFloat) -> Double {
            if abs(z - currentZoom) <= 0.03 { return 0.0 }
            if effectiveOptical.contains(where: { abs($0 - z) <= 0.06 }) {
                return -0.024 // Native physical optical switchover (1x / 2x / 3x / 5x)
            }
            if abs(z - 1.2) <= 0.05 || abs(z - 1.5) <= 0.05 {
                return 0.007 // Lossless 28mm / 35mm sensor-crop primes
            }
            if abs(z - 2.0) <= 0.05 {
                return 0.010 // Lossless 48MP 2x crop on dual/triple sensor systems
            }
            let lowerOpt = effectiveOptical.filter { $0 <= z + 0.02 }.max() ?? 1.0
            let digitalRatio = max(1.0, Double(z / max(0.5, lowerOpt)))
            let logDigitalCost = 0.018 + 0.034 * log2(digitalRatio)
            let excessAboveUpscale = max(0.0, Double(z - hardwareUpscaleCap))
            // Progressive upscale curve: lets truly distant subjects (small fill) reach 3.5x-5.0x cleanly
            // while keeping medium subjects anchored on sharp native optical rungs.
            let upscalePen = excessAboveUpscale > 0.0
                ? min(0.115, 0.026 * excessAboveUpscale + 0.011 * excessAboveUpscale * excessAboveUpscale)
                : 0.0
            return logDigitalCost + upscalePen
        }

        var evaluated: [ZoomCandidateTrace] = []
        evaluated.reserveCapacity(candidateZooms.count)

        var baselineCand = ZoomCandidateTrace(
            zoom: currentZoom, totalScore: 0.0, fillScore: fillUtility(measured),
            clutterAfter: baseClutter.clutterScore, clutterGain: 0.0,
            edgeCutPenalty: 0.0, qualityPenalty: 0.0, marginSafe: true, projectedFill: measured
        )
        var bestZoomInCand: ZoomCandidateTrace? = nil
        var bestZoomInVP = fullFrame
        var anyZoomInMarginSafe = false
        var anyZoomInBlockedByUpscale = false

        let baseDistArea: Double = distractors.reduce(0.0) { acc, d in
            let inter = d.intersection(fullFrame)
            guard !inter.isNull, !inter.isEmpty else { return acc }
            return acc + Double(inter.width * inter.height)
        }

        for z in candidateZooms {
            let relZ = Double(z / max(0.5, currentZoom))
            let isBase = abs(z - currentZoom) <= 0.03
            let vp = isBase
                ? fullFrame
                : simulatedPostAlignmentViewport(
                    heroBox: heroBox, heroAnchor: heroAnchor, role: role,
                    portraitBustBox: portraitBustBox, relZoom: relZ,
                    distractors: distractors, marginX: marginX
                )
            // Physical post-pan viewport centered freely on the hero (real 3D camera pans to center the subject
            // even if it currently sits near x=0 or y=1 in the pre-pan frame!).
            let span = CGFloat(min(1.0, max(0.15, 1.0 / max(1.0, relZ))))
            let physicalPostPanVP = isBase
                ? fullFrame
                : CGRect(x: heroBox.midX - span * 0.5, y: heroBox.midY - span * 0.5, width: span, height: span)
            let projHero = isBase ? heroBox : projectIntoViewport(heroBox, viewport: physicalPostPanVP)

            // Criterion 1: Hard subject & group containment in the TRUE POST-PAN centered frame with 4.5-5.5% safe margins
            var marginSafe = true
            if !isBase {
                let allowPortraitBustCrop = (role == .portrait && isWaistUpPortrait && portraitBustBox != nil && !isFaceOnlyHero)
                if allowPortraitBustCrop, let bust = portraitBustBox {
                    let bustVP = CGRect(x: bust.midX - span * 0.5, y: bust.midY - span * 0.5, width: span, height: span)
                    let projBust = projectIntoViewport(bust, viewport: bustVP)
                    if projBust.minX < marginX || projBust.maxX > (1.0 - marginX) ||
                       projBust.minY < 0.045 || projBust.maxY > 0.97 {
                        marginSafe = false
                    }
                } else {
                    let maxAllowedW = 1.0 - 2.0 * Double(marginX) + 0.012
                    let maxAllowedH = (role == .portrait && isWaistUpPortrait)
                        ? (1.02 - Double(marginY))
                        : (1.0 - 2.0 * Double(marginY) + 0.012)
                    if Double(projHero.width) > maxAllowedW || Double(projHero.height) > maxAllowedH {
                        marginSafe = false
                    }
                }
                if marginSafe && !protectedBoxes.isEmpty {
                    let reqVis: Double = (role == .group) ? 0.96 : 0.92
                    let protMargin: CGFloat = (role == .group) ? 0.045 : 0.030
                    for pBox in protectedBoxes {
                        let pp = projectIntoViewport(pBox, viewport: physicalPostPanVP)
                        if visibleFraction(pp, margin: protMargin) < reqVis {
                            marginSafe = false
                            break
                        }
                    }
                }
            }

            // Criterion 2: Post-zoom fill utility
            let projFill = isBase
                ? measured
                : measureSubjectFill(box: projHero, role: role, isFaceOnlyHero: isFaceOnlyHero, frameAspect: frameAspect)
            let fScore = fillUtility(projFill)

            // Criterion 3: Clutter & distractor reduction + empty dead-void trimming
            let vpClut = isBase
                ? baseClutter
                : evaluateViewportClutter(viewport: vp, heroBox: heroBox, distractors: distractors, raster: raster, sceneHints: sceneHints)
            let clutGain = max(-0.20, baseClutter.clutterScore - vpClut.clutterScore)
            let distractorClearBonus: Double = {
                guard !isBase, baseDistArea >= 0.035 else { return 0.0 }
                let vpDistArea: Double = distractors.reduce(0.0) { acc, d in
                    let inter = d.intersection(vp)
                    guard !inter.isNull, !inter.isEmpty else { return acc }
                    return acc + Double(inter.width * inter.height)
                }
                let removedFrac = max(0.0, (baseDistArea - vpDistArea) / max(1e-5, baseDistArea))
                return removedFrac >= 0.60 ? (0.068 * removedFrac) : 0.0
            }()
            let voidGain: Double = (!isBase && !isMinimalist && projFill <= spec.idealFill + 0.10 && baseClutter.deadVoidFraction >= 0.42)
                ? max(0.0, (baseClutter.deadVoidFraction - vpClut.deadVoidFraction) * 0.45 + 0.06 * min(1.0, (relZ - 1.0)))
                : 0.0

            // Criterion 4: Border partial-cut penalty on secondary objects (prefers clean borders without vetoing needed zoom)
            let deltaCuts = Double(vpClut.partialEdgeCuts - baseClutter.partialEdgeCuts)
            let edgeCutPen = deltaCuts > 0
                ? min(0.075, deltaCuts * 0.025)
                : max(-0.10, deltaCuts * 0.045) // Negative penalty = bonus when removing already-sliced border clutter!

            // Criterion 5: Optical quality preference vs digital upscale penalty
            let qualPen = opticalQualityPenalty(for: z)

            // Guard: never zoom into persistent severe clutter (e.g. crowded desk with 8+ competing objects where clutter stays >= 0.54)
            let clutterWorsenedPen: Double = (!isBase &&
                ((vpClut.clutterScore > baseClutter.clutterScore + 0.02 && vpClut.clutterScore >= 0.50) ||
                 (distractors.count >= 8 && vpClut.clutterScore >= baseClutter.clutterScore - 0.01 && vpClut.clutterScore >= 0.54)))
                ? 0.25
                : 0.0

            // High-magnification digital confidence guard: allow 3.5x-5.0x digital zoom cleanly when subject
            // is genuinely distant/small or removes major clutter, while blocking noisy low-confidence crops.
            let isNativeOpticalZ = effectiveOptical.contains(where: { abs($0 - z) <= 0.06 })
            let highMagGuardPen: Double = (!isBase && z > 3.2 && !isNativeOpticalZ &&
                                           (heroConfidence < 0.42 || (measured >= spec.minFill * 0.88 && clutGain < 0.12)))
                ? 0.22
                : 0.0

            let total = 0.50 * fScore + 0.42 * clutGain + distractorClearBonus + 0.16 * voidGain - edgeCutPen - qualPen - clutterWorsenedPen - highMagGuardPen
            let candTrace = ZoomCandidateTrace(
                zoom: z,
                totalScore: total,
                fillScore: fScore,
                clutterAfter: vpClut.clutterScore,
                clutterGain: clutGain,
                edgeCutPenalty: edgeCutPen,
                qualityPenalty: qualPen,
                marginSafe: marginSafe,
                projectedFill: projFill
            )
            evaluated.append(candTrace)

            if isBase {
                baselineCand = candTrace
            } else if marginSafe {
                anyZoomInMarginSafe = true
                if z > hardwareUpscaleCap { anyZoomInBlockedByUpscale = true }
                if let curBest = bestZoomInCand {
                    if total > curBest.totalScore {
                        bestZoomInCand = candTrace
                        bestZoomInVP = vp
                    }
                } else {
                    bestZoomInCand = candTrace
                    bestZoomInVP = vp
                }
            }
        }

        let centerMax = computeCenterCropMaxZoom(subjectBox: heroBox, currentZoom: currentZoom, qualityCeiling: qualityCeiling)

        // Require a clear compositional improvement AND dead-band (>= 0.15x) to avoid forced/micro zooming
        let minImprovementGain = 0.048
        guard let bestIn = bestZoomInCand else {
            let rsn: ZoomReasonCode = (role == .group) ? .noZoomGroupTooWide : (anyZoomInBlockedByUpscale ? .noZoomUpscaleCeiling : .noZoomEdgeCutRisk)
            let trace = makeTrace(
                state: .noZoomNeeded, reason: rsn,
                immediateZoom: currentZoom, postPanZoom: currentZoom, cMax: centerMax,
                projFill: measured, clutterAfter: baseClutter.clutterScore, cutsAfter: baseClutter.partialEdgeCuts,
                baseScore: baselineCand.totalScore, bestScore: baselineCand.totalScore,
                predictedFrame: fullFrame, candidates: evaluated
            )
            return OpticalZoomSolution(
                state: .noZoomNeeded, reasonCode: rsn,
                recommendedZoom: currentZoom, idealZoomAfterPan: currentZoom, centerCropMaxZoom: centerMax,
                requiresPanBeforeZoom: false, measuredFill: measured, spec: spec, trace: trace
            )
        }

        let gain = bestIn.totalScore - baselineCand.totalScore
        if gain < minImprovementGain || bestIn.zoom < currentZoom + 0.15 {
            let rsn: ZoomReasonCode
            if !anyZoomInMarginSafe {
                rsn = (role == .group) ? .noZoomGroupTooWide : .noZoomEdgeCutRisk
            } else if bestIn.zoom < currentZoom + 0.15 && gain >= minImprovementGain {
                rsn = .noZoomDeadBand
            } else if baselineCand.fillScore >= 0.78 && baseClutter.clutterScore < 0.35 {
                rsn = .noZoomIdealFraming
            } else {
                rsn = .noZoomInsufficientGain
            }
            let trace = makeTrace(
                state: .noZoomNeeded, reason: rsn,
                immediateZoom: currentZoom, postPanZoom: currentZoom, cMax: centerMax,
                projFill: measured, clutterAfter: baseClutter.clutterScore, cutsAfter: baseClutter.partialEdgeCuts,
                baseScore: baselineCand.totalScore, bestScore: bestIn.totalScore,
                predictedFrame: fullFrame, candidates: evaluated
            )
            return OpticalZoomSolution(
                state: .noZoomNeeded, reasonCode: rsn,
                recommendedZoom: currentZoom, idealZoomAfterPan: currentZoom, centerCropMaxZoom: centerMax,
                requiresPanBeforeZoom: false, measuredFill: measured, spec: spec, trace: trace
            )
        }

        // Snap chosen post-pan zoom to lens rungs cleanly while respecting quality ceiling
        let postPanZoom = snapZoomToLensRungs(
            rawZoom: bestIn.zoom,
            minZoom: currentZoom,
            maxAllowed: qualityCeiling,
            opticalSwitchovers: effectiveOptical,
            mustNotExceedCeiling: true
        )

        // Enforce strict pre-pan center-crop safety around (0.5, 0.5):
        // if subject is off-center so immediate center zoom would clip it, emit `.panBeforeZoom`
        // (`immediateZoom <= centerMax`, `idealZoomAfterPan = postPanZoom`) so app guides user to pan first then ramps zoom!
        let cappedImmediateRaw = min(postPanZoom, centerMax)
        let immediateZoom: CGFloat
        if cappedImmediateRaw < currentZoom + 0.12 {
            immediateZoom = currentZoom
        } else {
            immediateZoom = snapZoomToLensRungs(
                rawZoom: cappedImmediateRaw,
                minZoom: currentZoom,
                maxAllowed: centerMax,
                opticalSwitchovers: effectiveOptical,
                mustNotExceedCeiling: true
            )
        }
        let panLimited = postPanZoom > immediateZoom + 0.15

        let finalState: DirectorZoomState
        let finalReason: ZoomReasonCode
        if panLimited {
            finalState = .panBeforeZoom
            finalReason = .panFirstOffCenter
        } else if role == .group {
            finalState = .groupZoom
            finalReason = .zoomInGroupTighten
        } else if bestIn.clutterGain >= 0.08 && baselineCand.fillScore >= 0.62 {
            finalState = .zoomIn
            finalReason = .zoomInTrimClutter
        } else {
            finalState = .zoomIn
            finalReason = .zoomInSmallDistant
        }

        let bestVPStats = evaluateViewportClutter(
            viewport: bestZoomInVP, heroBox: heroBox, distractors: distractors, raster: raster, sceneHints: sceneHints
        )
        let trace = makeTrace(
            state: finalState,
            reason: finalReason,
            immediateZoom: immediateZoom,
            postPanZoom: postPanZoom,
            cMax: centerMax,
            projFill: bestIn.projectedFill,
            clutterAfter: bestVPStats.clutterScore,
            cutsAfter: bestVPStats.partialEdgeCuts,
            baseScore: baselineCand.totalScore,
            bestScore: bestIn.totalScore,
            predictedFrame: bestZoomInVP,
            candidates: evaluated
        )
        return OpticalZoomSolution(
            state: finalState,
            reasonCode: finalReason,
            recommendedZoom: immediateZoom,
            idealZoomAfterPan: postPanZoom,
            centerCropMaxZoom: centerMax,
            requiresPanBeforeZoom: panLimited,
            measuredFill: measured,
            spec: spec,
            trace: trace
        )
    }

    /// Main entry point: fuses multi-model evidence and solves the optimal 3D camera target & optical zoom.
    static func direct(
        detections: [DirectorDetection],
        raster: CompositionRaster,
        sceneHints: CompositionSceneHints,
        semanticAffinities: [String: Double],
        neuralProposals: [CompositionProposal],
        gaicProposals: [CompositionProposal] = [],
        incidentalBounds: [CGRect] = [],
        calibration: TrackingCalibration,
        pose: simd_quatd,
        currentZoom: CGFloat,
        allowedZooms: [CGFloat],
        portraitBounds: CGRect? = nil,
        poseProfile: AnatomicalPoseProfile? = nil,
        enableTemporalHysteresis: Bool = false,
        opticalZooms: [CGFloat]? = nil,
        upscaleThreshold: CGFloat? = nil,
        preferredRule: DirectorPreferredRule = .auto
    ) -> DirectorDecision {
        let now = ProcessInfo.processInfo.systemUptime
        let safeZoom = max(0.5, currentZoom)
        let safePose = simd_length(pose.vector) > 1e-6 ? simd_normalize(pose) : simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)

        // 1. Fuse masks with semantic detections & deduplicate across YOLO12s + OpenWorldPhotoYOLOE + Foreground Mask
        let fused = deduplicate(detections)
        let faceDets = fused.filter { $0.domain == .face && $0.confidence >= 0.20 }

        // 2. Fuse dense 256-box GAIC + evaluated SAMP/Charm neural proposals
        let combinedProposals = gaicProposals.isEmpty ? neuralProposals : (gaicProposals + neuralProposals)
        let neuralField = summarizeNeuralProposals(combinedProposals, fallbackBaseZoom: Double(safeZoom))
        let siglipScene = topSiglipScene(semanticAffinities)
        let horizonInfo = estimateHorizonAndRichness(detections: fused, raster: raster, sceneHints: sceneHints, affinities: semanticAffinities)
        let hasWideNatureDet = fused.contains {
            ($0.domain == .wideNature || wideNatureTokens.contains($0.label.lowercased())) && $0.confidence >= 0.18
        }
        let strongWideNature = fused.filter {
            $0.domain == .wideNature && $0.confidence >= 0.20 && $0.area >= 0.14
        }
        let strongArchitecture = fused.filter {
            $0.domain == .architecture && $0.confidence >= 0.28 && $0.area >= 0.14
        }
        let pureFlowerDets = fused.filter { $0.domain == .pureFlower && $0.confidence >= 0.16 }
        let sigHumanAffinity = max(
            semanticAffinities["person"] ?? 0.0,
            max(semanticAffinities["portrait_closeup"] ?? 0.0,
                max(semanticAffinities["portrait_fullbody"] ?? 0.0,
                    max(semanticAffinities["group"] ?? 0.0, semanticAffinities["person_scenery"] ?? 0.0)))
        )

        // 3. Composite Hero Scoring (confidence * area^0.42 * centerProximity * category * depth * neuralAttention * temporal)
        var fgCandidates: [RankedCandidate] = []
        fgCandidates.reserveCapacity(fused.count + 4)
        for d in fused {
            if d.isAttentionOnly { continue }
            if d.domain == .backgroundSurface || d.domain == .wideNature { continue }
            let lower = d.label.lowercased()
            if lower == "table" || lower == "dining table" || lower == "bàn ăn" { continue }
            let area = d.area
            // Keep both small distant subjects (>=0.08% area) AND full-bleed border-clipped subjects (<=100% area)
            let maxAllowedArea: Double = (d.domain == .human || d.domain == .face || d.domain == .animal ||
                                          d.domain == .food || d.domain == .pureFlower || d.domain == .object || d.domain == .vehicle)
                ? 1.001 : 0.96
            if area < 0.0008 || area > maxAllowedArea { continue }
            if d.domain == .foregroundMask && (isBottomStrip(d.boundingBox, center: d.center) || isSideWall(d.boundingBox)) {
                continue
            }

            let c = d.center
            let dAim = hypot(Double(c.x) - 0.50, Double(c.y) - 0.48)
            let aimW = 0.68 + 0.52 * exp(-(dAim * dAim) / (2.0 * 0.28 * 0.28))
            let dep = meanDepth(in: d.boundingBox, raster: raster)
            let depW = 0.65 + 0.70 * dep

            let hasFace: Bool = {
                if d.domain == .face { return true }
                guard d.domain == .human else { return false }
                if !d.faceBounds.isEmpty { return true }
                return faceDets.contains { f in
                    let fc = f.center
                    return fc.x >= d.boundingBox.minX - 0.03 &&
                        fc.x <= d.boundingBox.maxX + 0.03 &&
                        fc.y >= d.boundingBox.minY - 0.05 &&
                        fc.y <= d.boundingBox.minY + 0.48 * d.boundingBox.height
                }
            }()

            let touchesLR = d.boundingBox.minX <= 0.02 || d.boundingBox.maxX >= 0.98
            let touchesTB = d.boundingBox.minY <= 0.02 || d.boundingBox.maxY >= 0.98
            let isCornerHeadless = (d.domain == .human && touchesLR && touchesTB && !hasFace && area < 0.16 && dAim > 0.32)
            let edgeSliver = isEdgeSliver(d.boundingBox, domain: d.domain, hasFace: hasFace)

            // Hand-held object detection: headless hand entering from frame edge holding a non-wearable product yields to the object
            let wearableOrSportsGear: Set<String> = [
                "hat", "helmet", "eyeglasses", "sunglasses", "watch", "tie", "backpack", "handbag", "bag",
                "shoe", "sneaker", "skis", "surfboard", "baseball bat", "tennis racket", "umbrella",
                "mũ", "mũ bảo hiểm", "kính mắt", "kính râm", "đồng hồ đeo tay", "cà vạt", "ba lô", "balo",
                "túi xách", "túi cầm tay", "giày", "ván trượt tuyết", "ván lướt sóng", "gậy bóng chày", "vợt tennis", "chiếc ô"
            ]
            let isHandHoldingObject: Bool = {
                guard d.domain == .human && !hasFace && sigHumanAffinity < 0.030 else { return false }
                guard d.boundingBox.maxY >= 0.90 || d.boundingBox.minX <= 0.02 || d.boundingBox.maxX >= 0.98 else { return false }
                return fused.contains { other in
                    !wearableOrSportsGear.contains(other.label.lowercased()) &&
                    (other.domain == .food || other.domain == .object || other.domain == .pureFlower) &&
                    other.confidence >= 0.62 &&
                    other.area >= 0.18 * area &&
                    rectContainment(other.boundingBox, inside: d.boundingBox) >= 0.52
                }
            }()

            // Downweight background plate/platter when concrete food items sit on top of it
            let isContainerPlateUnderFood: Bool = {
                guard lower == "plate" || lower == "đĩa" else { return false }
                return fused.contains { other in
                    other.domain == .food &&
                    other.label.lowercased() != "plate" && other.label.lowercased() != "đĩa" &&
                    other.confidence >= 0.45 &&
                    rectContainment(other.boundingBox, inside: d.boundingBox) >= 0.55
                }
            }()

            let isPlantConfusableFood: Bool = {
                guard plantConfusableFoodTokens.contains(lower) else { return false }
                let overlapsFlora = pureFlowerDets.contains { fl in
                    rectIoU(d.boundingBox, fl.boundingBox) > 0.22 || rectContainment(fl.boundingBox, inside: d.boundingBox) > 0.45
                }
                return overlapsFlora || siglipScene == "flower" || siglipScene == "foliage"
            }()

            let isTextureFoodFalsePositive: Bool = {
                guard (d.domain == .food || d.domain == .object), d.confidence < 0.46 else { return false }
                let foodAff = max(semanticAffinities["food"] ?? 0.0,
                                  max(semanticAffinities["food_spread"] ?? 0.0, semanticAffinities["coffee_drink"] ?? 0.0))
                return foodAff < 0.022 &&
                    (siglipScene == "architecture" || siglipScene == "street" || siglipScene == "landscape" || siglipScene == "foliage")
            }()

            // Texture hallucination guard for rare animals falsely fired on flat grass/gravel/stone patterns
            let isTextureAnimalFalsePositive: Bool = {
                guard d.domain == .animal else { return false }
                let nonCocoReptileInsectTokens: Set<String> = [
                    "snake", "lizard", "frog", "insect", "beetle", "spider",
                    "rắn", "thằn lằn", "ếch", "côn trùng", "nhện"
                ]
                let rareCocoAnimalTokens: Set<String> = [
                    "bear", "elephant", "zebra", "giraffe", "gấu", "voi", "ngựa vằn", "hươu cao cổ"
                ]
                let isZeroShotReptile = nonCocoReptileInsectTokens.contains(lower)
                let isRareCoco = rareCocoAnimalTokens.contains(lower) && d.confidence < 0.56
                guard isZeroShotReptile || isRareCoco else { return false }
                let animalAff = max(semanticAffinities["animal"] ?? 0.0, semanticAffinities["pet_portrait"] ?? 0.0)
                guard animalAff < 0.024 && siglipScene != "animal" else { return false }
                if isZeroShotReptile {
                    // Open-vocab reptile/insect classes (not in COCO) need either SigLIP animal support or high-chroma focal pop
                    return true
                }
                let frameDepthMean = raster.foregroundDepth.isEmpty ? 0.5 : (raster.foregroundDepth.reduce(0.0, +) / Double(raster.foregroundDepth.count))
                return !(raster.hasCoreMLDepth && (dep - frameDepthMean) > 0.12)
            }()

            let catW: Double
            if isCornerHeadless || isHandHoldingObject || isPlantConfusableFood || isTextureFoodFalsePositive || isTextureAnimalFalsePositive {
                catW = 0.16
            } else {
                switch d.domain {
                case .human: catW = hasFace ? 1.55 : 1.28
                case .face: catW = 1.46
                case .animal: catW = 1.34
                case .pureFlower: catW = 1.24
                case .food: catW = 1.18
                case .vehicle, .object: catW = 1.10
                case .architecture: catW = 1.08
                case .foregroundMask: catW = 0.94
                case .pottedPlant, .furniture: catW = 0.82
                case .wideNature, .backgroundSurface: catW = 0.50
                }
            }

            let isPeripheralClipped = peripheralEquipmentTokens.contains(lower) &&
                (touchesLR || touchesTB) && dAim > 0.18
            var clipW = isPeripheralClipped ? 0.45 : 1.0
            if isContainerPlateUnderFood { clipW *= 0.45 }
            if edgeSliver { clipW *= 0.16 }

            var extraW = enableTemporalHysteresis ? DirectorTemporalState.shared.heroBonus(for: d, now: now) : 1.0
            if neuralField.hasLearnedScores {
                let dGaic = hypot(Double(c.x) - Double(neuralField.attentionCenter.x),
                                  Double(c.y) - Double(neuralField.attentionCenter.y))
                extraW *= (0.88 + 0.26 * exp(-(dGaic * dGaic) / (2.0 * 0.26 * 0.26)))
            }
            if d.domain == .human && !hasFace && d.confidence < 0.44 &&
                (sigHumanAffinity < 0.018 && Double(d.boundingBox.height) < Double(d.boundingBox.width) * 0.82) {
                extraW *= 0.40
            }
            if d.confidence < 0.40 && (d.domain == .object || d.domain == .furniture) &&
                (siglipScene == "animal" || siglipScene == "flower" || siglipScene == "foliage") {
                extraW *= 0.45
            }

            let confTerm = pow(max(0.05, d.confidence), 0.85)
            let areaTerm = min(0.86, max(0.09, pow(area, 0.42)))
            let score = confTerm * areaTerm * aimW * depW * catW * clipW * extraW
            fgCandidates.append(RankedCandidate(
                det: d, depth: dep, dAim: dAim, hasFace: hasFace,
                isCornerHeadless: isCornerHeadless || isHandHoldingObject,
                isEdgeSliver: edgeSliver,
                isSuppressedFood: isPlantConfusableFood || isTextureFoodFalsePositive || isTextureAnimalFalsePositive,
                heroScore: score
            ))
        }

        // Supplement with crisp depth + edge + chromatic/saliency foreground clusters for unlabeled subjects
        let sharpClusters = extractSharpForegroundClusters(raster: raster)
        for cl in sharpClusters.prefix(3) {
            if isSideWall(cl.bounds) || isEdgeSliver(cl.bounds, domain: .foregroundMask, hasFace: false) { continue }
            let overlapsExisting = fgCandidates.contains { existing in
                rectContainment(cl.bounds, inside: existing.det.boundingBox) > 0.42
            }
            if !overlapsExisting {
                let dAim = hypot(Double(cl.center.x) - 0.50, Double(cl.center.y) - 0.48)
                let conf = min(0.84, 0.46 + 0.20 * cl.meanDepth + 0.18 * cl.meanSharpness + 0.18 * cl.meanContrast)
                let det = DirectorDetection(
                    label: "foreground_sharp_object",
                    localizedLabel: "Chủ thể nổi bật",
                    boundingBox: cl.bounds,
                    anchor: cl.center,
                    confidence: conf,
                    domain: .foregroundMask
                )
                let aimW = 0.68 + 0.50 * exp(-(dAim * dAim) / (2.0 * 0.28 * 0.28))
                let depW = 0.65 + 0.65 * cl.meanDepth
                let attW: Double
                if neuralField.hasLearnedScores {
                    let dGaic = hypot(Double(cl.center.x) - Double(neuralField.attentionCenter.x),
                                      Double(cl.center.y) - Double(neuralField.attentionCenter.y))
                    attW = 0.86 + 0.28 * exp(-(dGaic * dGaic) / (2.0 * 0.25 * 0.25))
                } else {
                    attW = 1.0
                }
                let areaTerm = min(0.82, max(0.10, pow(cl.area, 0.42)))
                let sc = pow(conf, 0.85) * areaTerm * aimW * depW * 0.90 * attW
                fgCandidates.append(RankedCandidate(
                    det: det, depth: cl.meanDepth, dAim: dAim, hasFace: false,
                    isCornerHeadless: false, isEdgeSliver: false, isSuppressedFood: false, heroScore: sc
                ))
            }
        }
        fgCandidates.sort { $0.heroScore > $1.heroScore }

        // 4. Identify people (including distant full-body >= 0.18% area!), animals, objects, ensembles, and scenes.
        // Separate `.human` bodies from `.face` boxes so one person + their own face is NEVER miscounted as `group(2)`!
        let humanBodies = fgCandidates.filter {
            $0.det.domain == .human &&
            $0.det.confidence >= ($0.hasFace ? 0.24 : 0.34) &&
            $0.det.area >= ($0.hasFace ? 0.0010 : 0.0018) &&
            !$0.isCornerHeadless && !$0.isEdgeSliver
        }
        let orphanFaces = fgCandidates.filter { f in
            guard f.det.domain == .face, f.det.confidence >= 0.28, f.det.area >= 0.0010 else { return false }
            let fc = f.det.center
            return !humanBodies.contains { hb in
                hb.det.boundingBox.insetBy(dx: -0.05, dy: -0.06).contains(fc) ||
                rectContainment(f.det.boundingBox, inside: hb.det.boundingBox) >= 0.45
            }
        }
        let validPeople = (humanBodies + orphanFaces).sorted { $0.heroScore > $1.heroScore }

        let isGrandVistaScene = !strongWideNature.isEmpty &&
            (siglipScene == "landscape" || siglipScene == "sky_clouds" || siglipScene == "sunset")
        let validAnimals = fgCandidates.filter {
            $0.det.domain == .animal && !$0.isEdgeSliver && !$0.isSuppressedFood && $0.det.confidence >= 0.22 &&
            (!isGrandVistaScene || $0.det.area >= 0.006)
        }
        let namedNonPerson = fgCandidates.filter {
            $0.det.domain != .human && $0.det.domain != .face &&
            $0.det.domain != .architecture && $0.det.domain != .foregroundMask &&
            !$0.isEdgeSliver && !$0.isSuppressedFood &&
            $0.det.confidence >= 0.20
        }
        let maskInstances = fgCandidates.filter {
            $0.det.domain == .foregroundMask && !$0.isEdgeSliver && $0.det.area >= 0.005 && $0.det.area <= 0.78
        }
        let topNamed = namedNonPerson.first { $0.det.domain != .furniture && $0.det.domain != .pottedPlant }
        let topForegroundNonPerson = topNamed ?? maskInstances.first

        // Foreground-object vs tiny background bystander arbitration (never overrides genuine distant solo portrait or clear group!)
        let bystanderOverridden: Bool = {
            guard let p0 = validPeople.first, let obj = topForegroundNonPerson else { return false }
            let isClearGroup = validPeople.count >= 2 &&
                validPeople[0].det.confidence >= 0.65 &&
                validPeople[1].det.confidence >= 0.58 &&
                validPeople[1].heroScore >= 0.35 * validPeople[0].heroScore
            guard !isClearGroup else { return false }
            if !p0.hasFace && p0.det.confidence < 0.62 && obj.heroScore > p0.heroScore * 1.35 { return true }
            return p0.det.area < 0.08 && obj.depth >= p0.depth + 0.14 && obj.dAim <= 0.26 &&
                obj.det.area >= p0.det.area * 1.6 && obj.heroScore >= p0.heroScore * 1.15
        }()

        // Cohesive tabletop ensemble clustering (same-domain food/flower spreads, or identical items — never merges unrelated desk clutter!)
        let clusterableObjects = namedNonPerson.filter { $0.det.domain != .furniture && $0.det.domain != .pottedPlant }
        var companionBoxes: [CGRect] = []
        if clusterableObjects.count >= 2 {
            let lead = clusterableObjects[0]
            let allowEnsemble = (lead.det.domain == .food || lead.det.domain == .pureFlower)
            for nxt in clusterableObjects.dropFirst().prefix(5) {
                let compatibleDomain = allowEnsemble
                    ? (nxt.det.domain == lead.det.domain)
                    : (nxt.det.label.lowercased() == lead.det.label.lowercased())
                guard compatibleDomain else { continue }
                let gapX = max(0.0, max(lead.det.boundingBox.minX, nxt.det.boundingBox.minX) - min(lead.det.boundingBox.maxX, nxt.det.boundingBox.maxX))
                let gapY = max(0.0, max(lead.det.boundingBox.minY, nxt.det.boundingBox.minY) - min(lead.det.boundingBox.maxY, nxt.det.boundingBox.maxY))
                if nxt.heroScore >= 0.42 * lead.heroScore && abs(nxt.depth - lead.depth) < 0.20 && gapX < 0.28 && gapY < 0.28 {
                    let tentative = ([lead.det.boundingBox] + companionBoxes + [nxt.det.boundingBox]).reduce(lead.det.boundingBox) { $0.union($1) }
                    if tentative.width <= 0.84 && tentative.height <= 0.80 {
                        companionBoxes.append(nxt.det.boundingBox)
                    }
                }
            }
        }

        // Dense multi-object cluttered scene (e.g. crowded desk/workspace with >= 5 competing non-food objects spanning the frame)
        let isClutteredMultiObjectScene: Bool = {
            guard validPeople.isEmpty && validAnimals.isEmpty, clusterableObjects.count >= 5 else { return false }
            let lead = clusterableObjects[0]
            guard lead.det.domain != .food && lead.det.domain != .pureFlower && lead.det.area < 0.24 else { return false }
            guard clusterableObjects[1].heroScore >= 0.42 * lead.heroScore &&
                  clusterableObjects[2].heroScore >= 0.32 * lead.heroScore else { return false }
            let spread = unionRects(clusterableObjects.prefix(6).map(\.det.boundingBox))
            return spread.width >= 0.55 && spread.height >= 0.42
        }()

        // Prominent centered Vision Objectness / Foreground Mask (e.g. centered vintage stove or red fire hydrant not in COCO)
        let centeredVisualObject: DirectorDetection? = {
            if let m0 = maskInstances.first(where: { $0.det.area >= 0.16 && $0.det.area <= 0.72 && $0.dAim <= 0.22 && $0.det.confidence >= 0.52 }) {
                return m0.det
            }
            return fused
                .filter { d in
                    d.isAttentionOnly && d.label == "Chủ thể tiền cảnh" &&
                    d.confidence >= 0.50 && d.area >= 0.16 && d.area <= 0.72 &&
                    !isBottomStrip(d.boundingBox, center: d.center) && !isSideWall(d.boundingBox) &&
                    hypot(Double(d.center.x) - 0.50, Double(d.center.y) - 0.48) <= 0.22
                }
                .max { $0.confidence * sqrt($0.area) < $1.confidence * sqrt($1.area) }
        }()

        let furnitureHits = fgCandidates.filter { $0.det.domain == .furniture && !$0.isEdgeSliver && $0.det.confidence >= 0.30 }
        let isIndoorRoomCue = siglipScene == "indoor_room" || sceneHints.role == .indoorRoom
        let weakCornerItemOnly = topNamed.map {
            $0.det.confidence < 0.44 && $0.det.area < 0.018 && ($0.det.boundingBox.minX < 0.08 || $0.det.boundingBox.maxX > 0.92)
        } ?? false
        let isWholeIndoorRoom = isIndoorRoomCue &&
            (furnitureHits.count >= 2 || (furnitureHits.count == 1 && clusterableObjects.isEmpty) || weakCornerItemOnly)
        let isFrameAperture = (semanticAffinities["frame_aperture"] ?? 0.0) > 0.034 &&
            (sceneHints.role == .apertureView || siglipScene == "aperture" || (clusterableObjects.isEmpty && isIndoorRoomCue))
        let hasRealVistaNature = strongWideNature.contains { !groundCoverTokens.contains($0.label.lowercased()) }
        let hasChromaticVisualObject: Bool = {
            guard let vis = centeredVisualObject, raster.side >= 8,
                  raster.structuralChromaticAccentMap.count == raster.side * raster.side else { return false }
            let s = raster.side
            let x0 = max(0, min(s - 1, Int(Double(vis.boundingBox.minX) * Double(s))))
            let x1 = max(x0 + 1, min(s, Int(ceil(Double(vis.boundingBox.maxX) * Double(s)))))
            let y0 = max(0, min(s - 1, Int(Double(vis.boundingBox.minY) * Double(s))))
            let y1 = max(y0 + 1, min(s, Int(ceil(Double(vis.boundingBox.maxY) * Double(s)))))
            var sum = 0.0
            var cnt = 0
            for y in y0..<y1 {
                let row = y * s
                for x in x0..<x1 {
                    sum += raster.structuralChromaticAccentMap[row + x]
                    cnt += 1
                }
            }
            let meanChroma = cnt > 0 ? sum / Double(cnt) : 0.0
            return meanChroma >= 0.14
        }()
        let hasStrongCenteredMask = !isGrandVistaScene && !hasRealVistaNature && hasChromaticVisualObject &&
            (centeredVisualObject.map { $0.confidence >= 0.58 && $0.area >= 0.16 && hypot(Double($0.center.x) - 0.50, Double($0.center.y) - 0.48) <= 0.24 } ?? false)
        let hasStrongFocalSubject = hasStrongCenteredMask || fgCandidates.contains {
            (($0.det.domain == .pureFlower || $0.det.domain == .food) && $0.det.confidence >= 0.35 && !$0.isEdgeSliver && !$0.isSuppressedFood) ||
            (($0.det.domain == .vehicle || $0.det.domain == .object) &&
             $0.det.confidence >= 0.68 && $0.dAim <= 0.26 && $0.det.area >= 0.008 && !$0.isEdgeSliver && !$0.isSuppressedFood)
        }
        let dominantWideNature = !strongWideNature.isEmpty && validPeople.isEmpty && validAnimals.isEmpty && !hasStrongFocalSubject
        let hasArchVP = (sceneHints.refinedVanishingPoint?.confidence ?? raster.measuredVanishingPoint?.confidence ?? 0.0) >= 0.38
        let hasArchRoof = (sceneHints.archRoofTopY ?? raster.structuralArchRoofTopY) != nil
        let anyArchDet = fgCandidates.contains { $0.det.domain == .architecture && !$0.isEdgeSliver && $0.det.confidence >= 0.20 }
        let isPlainFlatTextureWall = strongArchitecture.isEmpty && !anyArchDet && !hasArchVP && !hasArchRoof &&
            raster.structuralSkyFraction < 0.04 &&
            (siglipScene == "architecture" || sceneHints.role == .architecture)
        let dominantArchitecture = validPeople.isEmpty && validAnimals.isEmpty && !isPlainFlatTextureWall &&
            (!strongArchitecture.isEmpty || siglipScene == "architecture" || siglipScene == "street" ||
             sceneHints.role == .architecture || sceneHints.role == .streetLeading) &&
            (topNamed.map { $0.det.area < 0.12 && ($0.dAim > 0.22 || $0.isEdgeSliver) } ?? true)

        // 5. Intelligent Hero & Photographic Role Resolution
        var role: DirectorPhotographicRole = .object
        var heroDomain: DirectorSubjectDomain = .object
        var heroLabel = "subject"
        var heroLocalized = "Chủ thể nổi bật"
        var heroConf = 0.72
        var heroBox = CGRect(x: 0.22, y: 0.22, width: 0.56, height: 0.56)
        var heroAnchor = CGPoint(x: 0.50, y: 0.48)
        var heroGazeX = 0.0
        var protectedBoxes: [CGRect] = []
        var isFaceOnlyHero = false
        var heroFaceBounds: CGRect? = nil
        var heroGroupFaces: [CGRect] = []
        var portraitBustBox: CGRect? = nil
        var noClearSubject = false

        if !validPeople.isEmpty && !bystanderOverridden {
            var distinctGroupMembers: [RankedCandidate] = []
            if let leadP = validPeople.first {
                distinctGroupMembers.append(leadP)
                let leadSharp = max(0.02, meanEdgeSharpness(in: leadP.det.boundingBox, raster: raster))
                for cand in validPeople.dropFirst() {
                    let candTouchesEdge = cand.det.boundingBox.minX <= 0.015 || cand.det.boundingBox.maxX >= 0.985
                    let isEdgeBystander = candTouchesEdge && !cand.hasFace &&
                        (cand.det.boundingBox.width < 0.15 || cand.det.area < 0.16 * leadP.det.area)
                    if isEdgeBystander { continue }
                    let depthDiff = abs(cand.depth - leadP.depth)
                    // Reject out-of-focus background bokeh people (different depth plane or much lower edge sharpness)
                    if raster.hasCoreMLDepth && depthDiff >= 0.22 { continue }
                    let candSharp = meanEdgeSharpness(in: cand.det.boundingBox, raster: raster)
                    if raster.hasCoreMLDepth && candSharp < 0.52 * leadSharp && depthDiff >= 0.08 { continue }
                    // Reject scattered headless background spectators across wide gaps (e.g. crowd behind fence)
                    let gapX = max(0.0, max(leadP.det.boundingBox.minX, cand.det.boundingBox.minX) - min(leadP.det.boundingBox.maxX, cand.det.boundingBox.maxX))
                    if !cand.hasFace && gapX > 0.22 && cand.det.area < 0.55 * leadP.det.area { continue }
                    guard cand.heroScore >= 0.30 * leadP.heroScore,
                          depthDiff < 0.35 else { continue }
                    let overlapsExisting = distinctGroupMembers.contains { m in
                        rectIoU(cand.det.boundingBox, m.det.boundingBox) >= 0.35 ||
                        rectContainment(cand.det.boundingBox, inside: m.det.boundingBox) >= 0.60
                    }
                    if !overlapsExisting {
                        distinctGroupMembers.append(cand)
                        if distinctGroupMembers.count >= 6 { break }
                    }
                }
            }
            // Also detect embracing couples merged into one body box when >= 2 distinct faces exist inside leadP!
            let distinctFacesInsideLead: [DirectorDetection] = {
                guard let leadP = validPeople.first else { return [] }
                let candidatesInBox = faceDets.filter {
                    $0.confidence >= 0.45 && leadP.det.boundingBox.insetBy(dx: -0.04, dy: -0.04).contains($0.center)
                }.sorted { $0.confidence > $1.confidence }
                var unique: [DirectorDetection] = []
                for f in candidatesInBox {
                    if !unique.contains(where: { rectIoU($0.boundingBox, f.boundingBox) >= 0.18 }) {
                        unique.append(f)
                    }
                }
                return unique
            }()

            if (distinctGroupMembers.count >= 2 &&
                distinctGroupMembers[1].heroScore >= 0.36 * distinctGroupMembers[0].heroScore &&
                abs(distinctGroupMembers[0].depth - distinctGroupMembers[1].depth) < 0.32) ||
               distinctFacesInsideLead.count >= 2 {
                let members = distinctGroupMembers
                let box = unionRects(members.map(\.det.boundingBox))
                let groupCount = max(members.count, distinctFacesInsideLead.count)
                role = .group
                heroDomain = .human
                heroBox = box
                let memberFaces = distinctFacesInsideLead.isEmpty
                    ? faceDets.filter { box.insetBy(dx: -0.04, dy: -0.04).contains($0.center) }
                    : distinctFacesInsideLead
                if !memberFaces.isEmpty {
                    let meanFaceY = memberFaces.map { Double($0.boundingBox.minY + 0.40 * $0.boundingBox.height) }.reduce(0.0, +) / Double(memberFaces.count)
                    heroAnchor = CGPoint(x: box.midX, y: CGFloat(meanFaceY))
                } else {
                    heroAnchor = CGPoint(x: box.midX, y: box.minY + 0.24 * box.height)
                }
                heroLabel = "group(\(groupCount))"
                heroLocalized = "Nhóm \(groupCount) người"
                heroConf = validPeople[0].det.confidence
                heroGroupFaces = memberFaces.map(\.boundingBox)
                protectedBoxes = members.map(\.det.boundingBox) + heroGroupFaces
            } else {
                let p0 = validPeople[0]
                heroBox = p0.det.boundingBox
                heroDomain = p0.det.domain
                let matchingFace = faceDets.first(where: { f in
                    let fc = f.center
                    return fc.x >= heroBox.minX - 0.04 && fc.x <= heroBox.maxX + 0.04 &&
                        fc.y >= heroBox.minY - 0.05 && fc.y <= heroBox.minY + 0.52 * heroBox.height
                })
                heroFaceBounds = matchingFace?.boundingBox ?? p0.det.faceBounds.first
                let maxFaceH = max(
                    Double(p0.det.faceBounds.map(\.height).max() ?? 0),
                    Double(matchingFace?.boundingBox.height ?? 0)
                )
                isFaceOnlyHero = (p0.det.domain == .face) || (maxFaceH >= 0.44 * Double(heroBox.height))

                let hasGrandLandmark = !strongWideNature.isEmpty ||
                    strongArchitecture.contains { $0.confidence >= 0.42 && $0.area >= 0.24 }
                let scenicContext = !isFaceOnlyHero &&
                    (siglipScene == "landscape" || siglipScene == "sky_clouds" || siglipScene == "sunset" ||
                     siglipScene == "person_scenery" || (hasGrandLandmark && siglipScene == "landscape")) &&
                    sceneHints.avoid.maxAvoid < 0.48 &&
                    p0.det.area >= 0.035 && p0.det.area < 0.16
                role = scenicContext ? .environmentalPortrait : .portrait

                if let lEye = poseProfile?.leftEye, let rEye = poseProfile?.rightEye,
                   heroBox.insetBy(dx: -0.05, dy: -0.05).contains(lEye) {
                    heroAnchor = CGPoint(x: (lEye.x + rEye.x) * 0.5, y: (lEye.y + rEye.y) * 0.5)
                } else if let explicitAnchor = p0.det.anchor,
                          (isFaceOnlyHero || heroBox.height < 0.34 || explicitAnchor.y <= heroBox.minY + 0.36 * heroBox.height) {
                    heroAnchor = explicitAnchor
                } else if let mf = matchingFace {
                    heroAnchor = CGPoint(x: mf.boundingBox.midX,
                                         y: mf.boundingBox.minY + 0.40 * mf.boundingBox.height)
                } else if let nose = poseProfile?.nose, heroBox.insetBy(dx: -0.05, dy: -0.05).contains(nose) {
                    heroAnchor = nose
                } else if isFaceOnlyHero {
                    heroAnchor = CGPoint(x: heroBox.midX, y: heroBox.minY + 0.40 * heroBox.height)
                } else {
                    heroAnchor = CGPoint(x: heroBox.midX, y: heroBox.minY + 0.17 * heroBox.height)
                }
                heroGazeX = abs(p0.det.gazeX) >= 0.05 ? p0.det.gazeX : (matchingFace?.gazeX ?? 0.0)
                heroLabel = p0.det.label
                heroLocalized = p0.det.localizedLabel
                heroConf = p0.det.confidence

                let knownFaces = !p0.det.faceBounds.isEmpty ? p0.det.faceBounds : (matchingFace.map { [$0.boundingBox] } ?? [])
                if role == .portrait {
                    if let measuredBust = portraitBounds,
                       heroBox.insetBy(dx: -0.04, dy: -0.04).contains(measuredBust),
                       measuredBust.contains(heroAnchor) {
                        portraitBustBox = measuredBust
                    } else if let fBox = knownFaces.first, !isFaceOnlyHero {
                        let bustTop = max(0.0, min(heroBox.minY, fBox.minY - 0.18 * fBox.height))
                        let bustBottom = min(heroBox.maxY, max(fBox.maxY + 0.10, fBox.minY + 2.65 * fBox.height))
                        portraitBustBox = CGRect(x: heroBox.minX, y: bustTop, width: heroBox.width, height: max(0.14, bustBottom - bustTop))
                    } else if !isFaceOnlyHero && heroBox.height >= 0.48 {
                        portraitBustBox = CGRect(x: heroBox.minX, y: heroBox.minY, width: heroBox.width, height: heroBox.height * 0.58)
                    }
                    if let bust = portraitBustBox {
                        protectedBoxes = knownFaces + [bust]
                    } else {
                        protectedBoxes = knownFaces.isEmpty ? [heroBox] : (knownFaces + [heroBox])
                    }
                } else {
                    protectedBoxes = knownFaces.isEmpty ? [heroBox] : (knownFaces + [heroBox])
                }
            }
        } else if let a0 = validAnimals.first,
                  topNamed.map({ $0.det.domain == .animal || a0.heroScore >= $0.heroScore * 0.72 }) ?? true {
            // Multi-animal group support: always preserve touching/overlapping same-species peers;
            // for separated animals, keep crisp same-species peers in the same depth plane (excludes distant bokeh decoys)
            let leadSharp = max(0.02, meanEdgeSharpness(in: a0.det.boundingBox, raster: raster))
            let coherentPeers = validAnimals.dropFirst().filter { nxt in
                let gapX = max(0.0, max(a0.det.boundingBox.minX, nxt.det.boundingBox.minX) - min(a0.det.boundingBox.maxX, nxt.det.boundingBox.maxX))
                let gapY = max(0.0, max(a0.det.boundingBox.minY, nxt.det.boundingBox.minY) - min(a0.det.boundingBox.maxY, nxt.det.boundingBox.maxY))
                let sameSpecies = nxt.det.localizedLabel.lowercased() == a0.det.localizedLabel.lowercased()
                let isTouchingSameSpecies = sameSpecies && gapX <= 0.04 && gapY <= 0.04
                if isTouchingSameSpecies {
                    return nxt.heroScore >= 0.28 * a0.heroScore && abs(nxt.depth - a0.depth) < 0.45
                }
                guard nxt.heroScore >= 0.38 * a0.heroScore else { return false }
                let maxGapX: CGFloat = (sameSpecies && nxt.det.confidence >= 0.68) ? 0.36 : 0.24
                let maxGapY: CGFloat = (sameSpecies && nxt.det.confidence >= 0.68) ? 0.28 : 0.24
                let isWideGap = gapX >= 0.24
                let maxDepthDiff = isWideGap ? 0.16 : 0.22
                let minSharpRatio = isWideGap ? 0.72 : 0.48
                guard abs(nxt.depth - a0.depth) < maxDepthDiff, gapX < maxGapX && gapY < maxGapY else { return false }
                let nxtSharp = meanEdgeSharpness(in: nxt.det.boundingBox, raster: raster)
                return nxtSharp >= minSharpRatio * leadSharp
            }
            if !coherentPeers.isEmpty && (coherentPeers[0].heroScore >= 0.35 * a0.heroScore) {
                let pets = [a0] + Array(coherentPeers.prefix(3))
                let uBox = unionRects(pets.map(\.det.boundingBox))
                if uBox.width <= 0.86 && uBox.height <= 0.84 {
                    role = .animal
                    heroDomain = .animal
                    heroBox = uBox
                    heroAnchor = CGPoint(x: uBox.midX, y: uBox.minY + 0.36 * uBox.height)
                    heroLabel = "\(a0.det.label)+\(pets.count - 1)"
                    heroLocalized = "Nhóm \(a0.det.localizedLabel.lowercased())"
                    heroConf = a0.det.confidence
                    protectedBoxes = pets.map(\.det.boundingBox)
                } else {
                    role = .animal
                    heroDomain = .animal
                    heroBox = a0.det.boundingBox
                    heroAnchor = a0.det.anchor ?? CGPoint(x: heroBox.midX, y: heroBox.minY + 0.30 * heroBox.height)
                    heroGazeX = a0.det.gazeX
                    heroLabel = a0.det.label
                    heroLocalized = a0.det.localizedLabel
                    heroConf = a0.det.confidence
                    protectedBoxes = [heroBox]
                }
            } else {
                role = .animal
                heroDomain = .animal
                heroBox = a0.det.boundingBox
                let gazeLeadShift = abs(a0.det.gazeX) >= 0.10 ? CGFloat(a0.det.gazeX) * heroBox.width * 0.14 : 0.0
                heroAnchor = a0.det.anchor ?? CGPoint(
                    x: min(heroBox.maxX - 0.02, max(heroBox.minX + 0.02, heroBox.midX + gazeLeadShift)),
                    y: heroBox.minY + 0.30 * heroBox.height
                )
                heroGazeX = a0.det.gazeX
                heroLabel = a0.det.label
                heroLocalized = a0.det.localizedLabel
                heroConf = a0.det.confidence
                protectedBoxes = [heroBox]
            }
        } else if isFrameAperture {
            role = .aperture
            heroDomain = .architecture
            heroBox = neuralField.bestBox
            heroAnchor = CGPoint(x: heroBox.midX, y: heroBox.midY)
            heroLabel = "frame_aperture"
            heroLocalized = "Khung nhìn qua cửa"
            heroConf = 0.78
        } else if isWholeIndoorRoom {
            role = .indoorRoom
            heroDomain = .furniture
            let items = fgCandidates.filter {
                ($0.det.domain == .furniture || $0.det.domain == .pottedPlant) && !$0.isEdgeSliver && $0.det.confidence >= 0.30
            }.prefix(4)
            heroBox = items.count >= 2 ? unionRects(items.map(\.det.boundingBox)) : CGRect(x: 0.12, y: 0.15, width: 0.76, height: 0.70)
            heroAnchor = CGPoint(x: 0.50, y: 0.50)
            heroLabel = "indoor_room"
            heroLocalized = "Không gian nội thất"
            heroConf = 0.80
        } else if dominantWideNature,
                  let wn = strongWideNature.max(by: { $0.confidence * sqrt($0.area) < $1.confidence * sqrt($1.area) }) {
            let wnLower = wn.label.lowercased()
            heroDomain = .wideNature
            let hasSkyDet = fused.contains { skyTokens.contains($0.label.lowercased()) && $0.confidence >= 0.18 }
            if groundCoverTokens.contains(wnLower) && !hasSkyDet &&
                siglipScene != "sky_clouds" && siglipScene != "sunset" && siglipScene != "landscape" {
                role = .foliage
                heroBox = neuralField.attentionBox
                heroAnchor = CGPoint(x: heroBox.midX, y: heroBox.midY)
                heroLabel = wn.label
                heroLocalized = wn.localizedLabel
                heroConf = wn.confidence
            } else if scenicFeatureTokens.contains(wnLower) && horizonInfo.horizonY == nil {
                role = .scene
                heroBox = wn.boundingBox
                heroAnchor = wn.anchor ?? wn.center
                heroLabel = wn.label
                heroLocalized = wn.localizedLabel
                heroConf = wn.confidence
            } else {
                let hy = horizonInfo.horizonY ?? 0.48
                role = .skyLandscape
                heroBox = CGRect(x: 0.10, y: max(0.05, hy - 0.16), width: 0.80, height: min(0.90, 0.32))
                heroAnchor = CGPoint(x: 0.50, y: hy)
                heroLabel = wn.label
                heroLocalized = horizonInfo.skyRich >= horizonInfo.groundRich * 0.92 ? "Bầu trời & mây" : wn.localizedLabel
                heroConf = max(0.76, wn.confidence)
            }
        } else if dominantArchitecture {
            heroDomain = .architecture
            let archDets = fgCandidates.filter { $0.det.domain == .architecture && !$0.isEdgeSliver && $0.det.confidence >= 0.20 }
            role = (siglipScene == "street" || sceneHints.role == .streetLeading) ? .street : .architecture
            if archDets.count >= 2 {
                var box = unionRects(archDets.prefix(5).map(\.det.boundingBox))
                if let roofY = sceneHints.archRoofTopY ?? raster.structuralArchRoofTopY,
                   roofY > 0.04, roofY < Double(box.minY) {
                    let ny = CGFloat(max(0.03, roofY - 0.02))
                    box = CGRect(x: box.minX, y: ny, width: box.width, height: max(0.16, box.maxY - ny))
                }
                heroBox = box
                heroAnchor = CGPoint(x: box.midX, y: box.minY + 0.46 * box.height)
                heroLabel = "architecture(\(archDets.count))"
                heroLocalized = "Cụm kiến trúc"
                heroConf = archDets[0].det.confidence
                protectedBoxes = [box]
            } else if let a0 = archDets.first {
                var box = a0.det.boundingBox
                if let roofY = sceneHints.archRoofTopY ?? raster.structuralArchRoofTopY,
                   roofY > 0.04, roofY < Double(box.minY) {
                    let ny = CGFloat(max(0.03, roofY - 0.02))
                    box = CGRect(x: box.minX, y: ny, width: box.width, height: max(0.16, box.maxY - ny))
                }
                heroBox = box
                heroAnchor = CGPoint(x: box.midX, y: box.minY + 0.46 * box.height)
                heroLabel = a0.det.label
                heroLocalized = a0.det.localizedLabel
                heroConf = a0.det.confidence
                protectedBoxes = [box]
            } else if role == .street, let vp = sceneHints.refinedVanishingPoint ?? raster.measuredVanishingPoint.map({ VanishingPointHint(point: $0.point, confidence: $0.confidence) }) {
                heroBox = CGRect(x: max(0.08, vp.point.x - 0.30), y: max(0.10, vp.point.y - 0.24), width: 0.60, height: 0.52)
                heroAnchor = vp.point
                heroLabel = "street_vp"
                heroLocalized = "Đường dẫn phối cảnh"
                heroConf = max(0.68, vp.confidence)
            } else {
                let att = neuralField.attentionBox
                let clampedX = max(0.12, min(0.28, att.minX))
                let clampedY = max(0.12, min(0.28, att.minY))
                heroBox = CGRect(
                    x: clampedX,
                    y: clampedY,
                    width: min(1.0 - clampedX - 0.08, max(0.44, att.width)),
                    height: min(1.0 - clampedY - 0.08, max(0.44, att.height))
                )
                heroAnchor = CGPoint(x: heroBox.midX, y: heroBox.midY)
                heroLabel = role.rawValue
                heroLocalized = role == .street ? "Góc phố" : "Công trình kiến trúc"
                heroConf = 0.74
            }
        } else if isPlainFlatTextureWall && (topNamed?.det.confidence ?? 0.0) < 0.55 {
            // Plain flat wall texture (brick/concrete/tile) with no architecture structure and no confident subject
            role = .scene
            heroDomain = .wideNature
            noClearSubject = true
            heroBox = CGRect(x: 0.15, y: 0.15, width: 0.70, height: 0.70)
            heroAnchor = CGPoint(x: 0.50, y: 0.50)
            heroLabel = "flat_wall_texture"
            heroLocalized = "Bề mặt phẳng đồng nhất"
            heroConf = 0.56
        } else if let visCenter = centeredVisualObject,
                  (topNamed == nil || (topNamed!.det.area < 0.032 && topNamed!.dAim > 0.28 && topNamed!.det.confidence < 0.65)) {
            // Prominent centered unlabeled foreground object (e.g. vintage stove, fire hydrant, sculpture) beats tiny corner decoys
            role = .object
            heroDomain = .foregroundMask
            heroBox = visCenter.boundingBox
            heroAnchor = visCenter.anchor ?? visCenter.center
            heroLabel = "foreground_centered_object"
            heroLocalized = "Chủ thể nổi bật"
            heroConf = visCenter.confidence
            protectedBoxes = [heroBox]
        } else if let food0 = topNamed, food0.det.domain == .food,
                  !(food0.det.area < 0.032 && food0.dAim > 0.28 &&
                    (maskInstances.first.map { $0.det.area >= 0.16 && $0.dAim <= 0.24 && $0.heroScore > food0.heroScore * 1.05 } ?? false)) {
            role = .food
            heroDomain = .food
            if !companionBoxes.isEmpty {
                let allB = [food0.det.boundingBox] + companionBoxes
                heroBox = unionRects(allB)
                heroAnchor = CGPoint(x: heroBox.midX, y: heroBox.midY)
                heroLabel = "\(food0.det.label)+\(companionBoxes.count)"
                heroLocalized = "Cụm \(food0.det.localizedLabel.lowercased())"
                protectedBoxes = allB
            } else {
                heroBox = food0.det.boundingBox
                heroAnchor = food0.det.anchor ?? food0.det.center
                heroLabel = food0.det.label
                heroLocalized = food0.det.localizedLabel
                protectedBoxes = [heroBox]
            }
            heroConf = food0.det.confidence
        } else if let obj0 = topNamed,
                  obj0.det.domain != .furniture && obj0.det.domain != .pottedPlant &&
                  !(obj0.det.confidence < 0.42 && obj0.dAim > 0.36 && (maskInstances.first?.heroScore ?? 0) > obj0.heroScore * 1.6) &&
                  !((obj0.det.domain == .object || obj0.det.domain == .food) && obj0.det.area < 0.032 && obj0.dAim > 0.28 &&
                    (maskInstances.first.map { $0.det.area >= 0.16 && $0.dAim <= 0.24 && $0.heroScore > obj0.heroScore * 1.05 } ?? false)) &&
                  (obj0.dAim <= 0.42 || obj0.det.confidence >= 0.45 || obj0.det.domain == .pureFlower ||
                   (siglipScene != "flower" && siglipScene != "foliage" && siglipScene != "sky_clouds" && siglipScene != "sunset" && siglipScene != "landscape")) {
            role = obj0.det.domain == .animal ? .animal : (obj0.det.domain == .vehicle ? .vehicle : (obj0.det.domain == .pureFlower ? .flower : .object))
            heroDomain = obj0.det.domain
            if !companionBoxes.isEmpty && role == .object {
                let allB = [obj0.det.boundingBox] + companionBoxes
                heroBox = unionRects(allB)
                heroAnchor = CGPoint(x: heroBox.midX, y: heroBox.midY)
                heroLabel = "\(obj0.det.label)+\(companionBoxes.count)"
                heroLocalized = "Cụm \(obj0.det.localizedLabel.lowercased())"
                protectedBoxes = allB
            } else {
                heroBox = obj0.det.boundingBox
                heroAnchor = obj0.det.anchor ?? obj0.det.center
                heroLabel = obj0.det.label
                heroLocalized = obj0.det.localizedLabel
                protectedBoxes = [heroBox]
            }
            heroConf = obj0.det.confidence
        } else if let f = fgCandidates.first(where: { $0.det.domain == .pureFlower && !$0.isEdgeSliver && $0.det.confidence >= 0.16 && $0.det.area < 0.78 }) {
            role = .flower
            heroDomain = .pureFlower
            heroBox = f.det.boundingBox
            heroAnchor = f.det.anchor ?? f.det.center
            heroLabel = f.det.label
            heroLocalized = f.det.localizedLabel
            heroConf = f.det.confidence
            protectedBoxes = [heroBox]
        } else if siglipScene == "foliage",
                  (semanticAffinities["foliage"] ?? 0.0) >= 0.048 || (semanticAffinities["forest_woods"] ?? 0.0) >= 0.048 {
            role = .foliage
            if let m0 = maskInstances.first(where: { !$0.isEdgeSliver }), m0.det.area >= 0.03 {
                heroDomain = .foregroundMask
                heroBox = m0.det.boundingBox
                heroAnchor = m0.det.anchor ?? m0.det.center
                heroLabel = "foliage_mask"
                heroLocalized = "Tán lá thiên nhiên"
                heroConf = max(0.72, m0.det.confidence)
            } else {
                heroDomain = .wideNature
                heroBox = neuralField.attentionBox
                heroAnchor = CGPoint(x: heroBox.midX, y: heroBox.midY)
                heroLabel = "foliage"
                heroLocalized = "Mảng xanh thiên nhiên"
                heroConf = 0.70
            }
            protectedBoxes = [heroBox]
        } else if siglipScene == "sky_clouds" || siglipScene == "sunset" || siglipScene == "landscape" ||
                  siglipScene == "person_scenery" || (hasWideNatureDet && horizonInfo.horizonY != nil) ||
                  sceneHints.role == .landscapeSky {
            let hy = horizonInfo.horizonY ?? 0.48
            role = .skyLandscape
            heroDomain = .wideNature
            heroBox = CGRect(x: 0.10, y: max(0.05, hy - 0.16), width: 0.80, height: min(0.90, 0.32))
            heroAnchor = CGPoint(x: 0.50, y: hy)
            heroLabel = "sky_landscape"
            heroLocalized = horizonInfo.skyRich >= horizonInfo.groundRich * 0.92 ? "Bầu trời & mây" : "Cảnh quan rộng"
            heroConf = 0.78
        } else if let obj0 = topForegroundNonPerson,
                  obj0.det.confidence >= 0.42 && obj0.heroScore >= 0.055 {
            role = obj0.det.domain == .vehicle ? .vehicle : .object
            heroDomain = obj0.det.domain
            heroBox = obj0.det.boundingBox
            heroAnchor = obj0.det.anchor ?? obj0.det.center
            heroLabel = obj0.det.label
            heroLocalized = obj0.det.localizedLabel
            heroConf = obj0.det.confidence
            protectedBoxes = [heroBox]
        } else {
            // Honest No-Clear-Subject fallback: do not hallucinate random corner crops or false zooms!
            role = .scene
            heroDomain = .wideNature
            noClearSubject = true
            heroBox = CGRect(x: 0.15, y: 0.15, width: 0.70, height: 0.70)
            heroAnchor = CGPoint(x: 0.50, y: 0.50)
            heroLabel = "scene_ambient"
            heroLocalized = "Khung cảnh tổng thể"
            heroConf = 0.58
        }

        // 6. Solve Multi-Candidate Compositional Zoom (Post-Alignment Scoring + Center-Crop Constraint)
        let isMinimalist = (semanticAffinities["minimalist_space"] ?? 0.0) > 0.032 ||
            (semanticAffinities["single_product"] ?? 0.0) > 0.040
        let isWaterReflection = (semanticAffinities["water_reflection"] ?? 0.0) > 0.045
        let sensorAspect = calibration.aspect.isFinite && calibration.aspect > 0.1 ? calibration.aspect : 0.75
        let distractorBoxes = extractDistractorBoxes(
            fused: fused, incidentalBounds: incidentalBounds, heroBox: heroBox, protectedBoxes: protectedBoxes
        )
        let rawFillForSmoothing = measureSubjectFill(
            box: heroBox, role: role, isFaceOnlyHero: isFaceOnlyHero, frameAspect: sensorAspect
        )
        let smoothedFillOverride: Double? = enableTemporalHysteresis
            ? DirectorTemporalState.shared.smoothSubjectFill(rawFillForSmoothing, heroBounds: heroBox, domain: heroDomain, now: now)
            : nil

        let zoomSolution = solveCompositionalZoom(
            heroBox: heroBox,
            heroAnchor: heroAnchor,
            protectedBoxes: protectedBoxes,
            portraitBustBox: portraitBustBox,
            distractors: distractorBoxes,
            raster: raster,
            sceneHints: sceneHints,
            role: role,
            isFaceOnlyHero: isFaceOnlyHero,
            faceBounds: heroFaceBounds,
            groupFaces: heroGroupFaces,
            isMinimalist: isMinimalist,
            noClearSubject: noClearSubject,
            isClutteredMultiObjectScene: isClutteredMultiObjectScene,
            frameAspect: sensorAspect,
            currentZoom: safeZoom,
            allowedZooms: allowedZooms,
            opticalZooms: opticalZooms,
            upscaleThreshold: upscaleThreshold,
            smoothedFillOverride: smoothedFillOverride,
            heroConfidence: heroConf
        )
        let stabilizedResult = enableTemporalHysteresis
            ? DirectorTemporalState.shared.stabilizeZoom(
                proposedZoom: zoomSolution.recommendedZoom,
                proposedState: zoomSolution.state,
                centerCropMax: zoomSolution.centerCropMaxZoom,
                now: now
            )
            : (zoom: zoomSolution.recommendedZoom, heldByDwell: false)
        let stabilizedZoom = stabilizedResult.zoom
        let resolvedZoomTrace: ZoomDecisionTrace = stabilizedResult.heldByDwell
            ? ZoomDecisionTrace(
                state: zoomSolution.trace.state,
                reasonCode: .noZoomTemporalHold,
                subjectFill: zoomSolution.trace.subjectFill,
                projectedFill: zoomSolution.trace.projectedFill,
                idealFill: zoomSolution.trace.idealFill,
                clutterBefore: zoomSolution.trace.clutterBefore,
                clutterAfter: zoomSolution.trace.clutterAfter,
                clutterRemoved: zoomSolution.trace.clutterRemoved,
                distractorBoxes: zoomSolution.trace.distractorBoxes,
                partialEdgeCutsBefore: zoomSolution.trace.partialEdgeCutsBefore,
                partialEdgeCutsAfter: zoomSolution.trace.partialEdgeCutsAfter,
                baselineScore: zoomSolution.trace.baselineScore,
                bestScore: zoomSolution.trace.bestScore,
                scoreGain: zoomSolution.trace.scoreGain,
                immediateSafeZoom: stabilizedZoom,
                postPanZoom: zoomSolution.trace.postPanZoom,
                centerCropMaxZoom: zoomSolution.trace.centerCropMaxZoom,
                upscaleCeiling: zoomSolution.trace.upscaleCeiling,
                predictedPostZoomFrame: zoomSolution.trace.predictedPostZoomFrame,
                candidates: zoomSolution.trace.candidates
            )
            : zoomSolution.trace

        // Fast-return for No-Clear-Subject scenes: keep centered equilibrium (or zoom back out to 1.0x if zoomed in)
        if noClearSubject {
            let solved = solveAimAndCrop(
                anchor: heroAnchor,
                destG: CGPoint(x: 0.50, y: 0.50),
                relZoom: max(0.35, Double(stabilizedZoom / safeZoom)),
                calibration: calibration
            )
            let aimWorldRay = safePose.act(solved.aimDeviceRay)
            let zoomChanged = abs(stabilizedZoom - safeZoom) >= 0.10
            let expText = zoomChanged
                ? String(format: "Cảnh không có chủ thể tách biệt — lùi về %.1fx giữ toàn cảnh cân đối", stabilizedZoom)
                : "Cảnh không có chủ thể tách biệt rõ — giữ nguyên khung hình cân đối tự nhiên"
            return DirectorDecision(
                role: .scene,
                heroLabel: heroLabel,
                heroLocalizedLabel: heroLocalized,
                heroBounds: heroBox,
                heroAnchor: heroAnchor,
                destinationPoint: CGPoint(x: 0.50, y: 0.50),
                aimPointInSource: solved.aim,
                aimWorldRay: aimWorldRay,
                rotation: solved.rotation,
                recommendedZoom: stabilizedZoom,
                confidence: heroConf,
                usesCenter: true,
                preservesOriginalFrame: !zoomChanged,
                ruleName: DirectorCompositionStyle.keepNatural.rawValue,
                compositionStyle: .keepNatural,
                explanation: expText,
                detectedHorizonY: horizonInfo.horizonY,
                zoomState: zoomSolution.state,
                idealZoomAfterPan: zoomSolution.idealZoomAfterPan,
                centerCropMaxZoom: zoomSolution.centerCropMaxZoom,
                requiresPanBeforeZoom: false,
                centerCropVisibleFrame: centerCropFrame(currentZoom: safeZoom, targetZoom: stabilizedZoom),
                subjectFillMetric: zoomSolution.measuredFill,
                targetFillMetric: zoomSolution.spec.idealFill,
                allDetections: fused,
                zoomTrace: resolvedZoomTrace
            )
        }

        // Immediate Ultra-Wide / Zoom-Out execution when subject is cramped or oversized at 1x
        if zoomSolution.state == .zoomOut && stabilizedZoom < safeZoom - 0.10 && stabilizedZoom <= 0.65 {
            let destG = CGPoint(x: 0.50, y: (role == .portrait || role == .group) ? 0.42 : 0.50)
            let solved = solveAimAndCrop(
                anchor: heroAnchor,
                destG: destG,
                relZoom: max(0.35, Double(stabilizedZoom / safeZoom)),
                calibration: calibration
            )
            let aimWorldRay = safePose.act(solved.aimDeviceRay)
            let explanation = buildExplanation(
                role: role,
                localizedLabel: heroLocalized,
                destG: solved.actualDest,
                zoom: stabilizedZoom,
                currentZoom: safeZoom,
                style: .ultraWide,
                horizonY: horizonInfo.horizonY,
                zoomState: zoomSolution.state,
                requiresPanBeforeZoom: false,
                idealZoomAfterPan: zoomSolution.idealZoomAfterPan
            )
            if enableTemporalHysteresis {
                DirectorTemporalState.shared.commit(
                    heroBounds: heroBox, domain: heroDomain, anchor: heroAnchor,
                    dest: solved.actualDest, role: role, zoom: stabilizedZoom,
                    zoomState: zoomSolution.state, now: now
                )
            }
            return DirectorDecision(
                role: role,
                heroLabel: heroLabel,
                heroLocalizedLabel: heroLocalized,
                heroBounds: heroBox,
                heroAnchor: heroAnchor,
                destinationPoint: solved.actualDest,
                aimPointInSource: solved.aim,
                aimWorldRay: aimWorldRay,
                rotation: solved.rotation,
                recommendedZoom: stabilizedZoom,
                confidence: max(0.45, min(0.98, heroConf)),
                usesCenter: true,
                preservesOriginalFrame: false,
                ruleName: DirectorCompositionStyle.ultraWide.rawValue,
                compositionStyle: .ultraWide,
                explanation: explanation,
                detectedHorizonY: horizonInfo.horizonY,
                zoomState: zoomSolution.state,
                idealZoomAfterPan: zoomSolution.idealZoomAfterPan,
                centerCropMaxZoom: zoomSolution.centerCropMaxZoom,
                requiresPanBeforeZoom: false,
                centerCropVisibleFrame: centerCropFrame(currentZoom: safeZoom, targetZoom: stabilizedZoom),
                subjectFillMetric: zoomSolution.measuredFill,
                targetFillMetric: zoomSolution.spec.idealFill,
                allDetections: fused,
                zoomTrace: resolvedZoomTrace
            )
        }

        // 7. Build Zoom Rungs strictly faithful to the Compositional Zoom Solution & Center-Crop Constraint (1.0x - 5.0x)
        let bw = max(0.015, Double(heroBox.width))
        let bh = max(0.015, Double(heroBox.height))
        let minHardwareZoom = allowedZooms.min() ?? 1.0
        let maxHardwareZoom = max(safeZoom, allowedZooms.max() ?? 5.0)

        var zoomRungs: [CGFloat] = []
        func appendZoomRung(_ candidateZoom: CGFloat) {
            guard candidateZoom.isFinite,
                  candidateZoom >= min(0.5, minHardwareZoom) - 0.02,
                  candidateZoom <= max(safeZoom, maxHardwareZoom) + 0.02 else { return }
            if zoomSolution.state.isZoomInFamily && candidateZoom > zoomSolution.centerCropMaxZoom + 1e-4 {
                return
            }
            if !zoomRungs.contains(where: { abs($0 - candidateZoom) < 0.04 }) {
                zoomRungs.append(candidateZoom)
            }
        }

        appendZoomRung(stabilizedZoom)
        if zoomSolution.state.isZoomInFamily && stabilizedZoom > safeZoom + 0.12 {
            // Only evaluate valid zoomed rungs near stabilizedZoom (never let 1x steal a required optical zoom!)
            for opt in [CGFloat(1.2), 1.5, 2.0, 2.5, 3.0, 3.5, 4.0, 4.5, 5.0] + allowedZooms {
                if opt >= max(safeZoom + 0.14, stabilizedZoom * 0.86) &&
                   opt <= min(zoomSolution.centerCropMaxZoom, stabilizedZoom * 1.12) {
                    appendZoomRung(opt)
                }
            }
        }
        if zoomRungs.isEmpty {
            zoomRungs.append(safeZoom)
        }

        // Adjust sky landscape anchor ONLY if a genuine localized sun/moon disk exists (never overcast cloud corners)
        var effectiveAnchor = heroAnchor
        if role == .skyLandscape, let hy = horizonInfo.horizonY,
           let sunX = brightSkyAccentX(horizonY: hy, raster: raster, detections: fused) {
            effectiveAnchor = CGPoint(x: sunX, y: hy)
        }

        // Precompute rich contextual geometric & semantic cues for dynamic 9-rule composition selection
        let apertureHint = raster.frameInFrameAperture
        let frameApertureAff = semanticAffinities["frame_aperture"] ?? 0.0
        // Gate Frame-in-Frame strictly to real semantic/architectural apertures so normal centered subjects
        // (food, portraits, pets with higher center attention than border attention) never trigger false Frame-in-Frame.
        let hasSemanticAperture = frameApertureAff > 0.032 || isFrameAperture || sceneHints.role == .apertureView
        let hasStructuralArchAperture = (role == .architecture || role == .indoorRoom || role == .street) &&
            (apertureHint?.strength ?? 0.0) >= 0.45
        let apertureStrength: Double = hasSemanticAperture
            ? max(apertureHint?.strength ?? 0.0, min(1.0, frameApertureAff * 14.0))
            : (hasStructuralArchAperture ? (apertureHint?.strength ?? 0.0) * 0.72 : 0.0)

        let resolvedVP: VanishingPointHint? = sceneHints.refinedVanishingPoint
            ?? raster.measuredVanishingPoint.map { VanishingPointHint(point: $0.point, confidence: $0.confidence) }
        let streetPerspAff = semanticAffinities["street_perspective"] ?? 0.0
        let isPerspectiveSceneRole = (role == .street || role == .architecture || role == .indoorRoom ||
            role == .skyLandscape || role == .environmentalPortrait || sceneHints.role == .streetLeading)
        let vpStrength: Double = {
            if isPerspectiveSceneRole || streetPerspAff > 0.032 {
                return max(
                    resolvedVP?.confidence ?? 0.0,
                    streetPerspAff > 0.032 ? min(0.85, streetPerspAff * 12.0) : 0.0
                )
            }
            // Tight non-perspective subjects (closeup portraits, food, flowers) require very strong explicit VP evidence
            if let refined = sceneHints.refinedVanishingPoint, refined.confidence >= 0.72 {
                return refined.confidence
            }
            return 0.0
        }()

        let negSpaceInfo = raster.negativeSpaceVector(around: effectiveAnchor, gaze: CGFloat(heroGazeX))
        let blankMean: Double = raster.structuralBlankSurface.isEmpty
            ? 0.0
            : (raster.structuralBlankSurface.reduce(0.0, +) / Double(raster.structuralBlankSurface.count))
        let preAvoid = sceneHints.avoid
        let preClutterSum = preAvoid.left + preAvoid.right + preAvoid.top + preAvoid.bottom
        let sceneIsCalmForNegSpace = !isClutteredMultiObjectScene && distractorBoxes.count <= 1 && preClutterSum < 0.35
        let negSpaceStrength = sceneIsCalmForNegSpace
            ? max(negSpaceInfo.openness, max(blankMean, isMinimalist ? 0.72 : 0.0))
            : 0.0
        let archSymAff = semanticAffinities["architecture_symmetry"] ?? 0.0
        let fullDiagFlow = diagonalFlowScore(raster: raster, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let gazeActive = abs(heroGazeX) >= 0.09
        let isOrganicSpiralRole = (role == .flower || role == .food || role == .animal ||
            role == .portrait || role == .environmentalPortrait || role == .foliage)

        let isPortraitSensor = sensorAspect < 0.88
        let isSquareSensor = sensorAspect >= 0.88 && sensorAspect <= 1.12

        var candidates: [FramingCandidate] = []
        if (zoomSolution.state == .noZoomNeeded || zoomSolution.state == .noSubject) && !zoomSolution.requiresPanBeforeZoom {
            candidates.append(FramingCandidate(
                destG: effectiveAnchor, zoom: safeZoom, style: .keepNatural,
                aim: CGPoint(x: 0.5, y: 0.5), rotation: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1),
                futureCalib: calibration, cropBox: CGRect(x: 0, y: 0, width: 1, height: 1), isBaseline: true
            ))
        }

        for z in zoomRungs {
            let relZ = max(0.35, Double(z / safeZoom))
            // When off-center subject needs pan-before-zoom, size destination style targets for the post-pan ideal zoom
            // so the user pans the subject straight into a comfortable post-pan framing zone!
            let sizingRelZ = zoomSolution.requiresPanBeforeZoom
                ? max(relZ, Double(zoomSolution.idealZoomAfterPan / safeZoom))
                : relZ
            let projW = bw * sizingRelZ
            let projH = bh * sizingRelZ

            var styleDests: [(CGPoint, DirectorCompositionStyle)] = []
            switch role {
            case .skyLandscape:
                let accentX: Double = (effectiveAnchor.x != 0.50) ? (effectiveAnchor.x < 0.50 ? 0.382 : 0.618) : 0.50
                if isWaterReflection || preferredRule == .centerSymmetry {
                    styleDests.append((CGPoint(x: 0.50, y: 0.50), .mirrorHorizon))
                }
                styleDests.append((CGPoint(x: accentX, y: 0.667), .lowHorizonSky))
                styleDests.append((CGPoint(x: accentX, y: 0.333), .highHorizonGround))
                styleDests.append((CGPoint(x: 0.382, y: 0.618), .goldenRatio))
                styleDests.append((CGPoint(x: 0.618, y: 0.382), .goldenRatio))
                styleDests.append((CGPoint(x: 0.50, y: 0.58), .ruleOfThirds))
                if negSpaceStrength >= 0.44 || preferredRule == .negativeSpace {
                    styleDests.append((CGPoint(x: 0.50, y: 0.68), .negativeSpace))
                }
                if vpStrength >= 0.30 || preferredRule == .leadingLines {
                    let vpY = max(0.32, min(0.62, Double(resolvedVP?.point.y ?? 0.48)))
                    styleDests.append((CGPoint(x: 0.50, y: vpY), .leadingLines))
                }
                if fullDiagFlow >= 0.46 || preferredRule == .diagonal {
                    styleDests.append((CGPoint(x: 0.382, y: 0.382), .diagonalDynamic))
                    styleDests.append((CGPoint(x: 0.618, y: 0.618), .diagonalDynamic))
                }
                if preferredRule == .goldenSpiral {
                    styleDests.append((CGPoint(x: 0.618, y: 0.382), .goldenSpiral))
                    styleDests.append((CGPoint(x: 0.382, y: 0.618), .goldenSpiral))
                }
                if apertureStrength >= 0.28 || preferredRule == .frameInFrame {
                    styleDests.append((CGPoint(x: 0.50, y: 0.50), .frameInFrame))
                }

            case .aperture:
                let apX = max(0.32, min(0.68, Double(apertureHint?.innerRect.midX ?? 0.50)))
                let apY = max(0.32, min(0.68, Double(apertureHint?.innerRect.midY ?? 0.50)))
                styleDests.append((CGPoint(x: apX, y: apY), .frameInFrame))
                styleDests.append((CGPoint(x: 0.50, y: 0.50), .frameInFrame))
                styleDests.append((CGPoint(x: 0.50, y: 0.46), .frameInFrame))
                if preferredRule != .auto && preferredRule != .frameInFrame {
                    styleDests.append((CGPoint(x: 0.382, y: 0.382), .goldenRatio))
                    styleDests.append((CGPoint(x: 0.618, y: 0.382), .goldenRatio))
                    styleDests.append((CGPoint(x: 0.333, y: 0.333), .ruleOfThirds))
                    styleDests.append((CGPoint(x: 0.50, y: 0.50), .symmetry))
                }

            case .indoorRoom:
                styleDests.append((CGPoint(x: 0.50, y: 0.50), .symmetry))
                if vpStrength >= 0.28 || preferredRule == .leadingLines {
                    let vpX = max(0.34, min(0.66, Double(resolvedVP?.point.x ?? 0.50)))
                    let vpY = max(0.34, min(0.60, Double(resolvedVP?.point.y ?? 0.46)))
                    styleDests.append((CGPoint(x: vpX, y: vpY), .leadingLines))
                }
                if apertureStrength >= 0.28 || preferredRule == .frameInFrame {
                    styleDests.append((CGPoint(x: 0.50, y: 0.48), .frameInFrame))
                }
                if preferredRule != .auto && preferredRule != .centerSymmetry {
                    styleDests.append((CGPoint(x: 0.382, y: 0.44), .goldenRatio))
                    styleDests.append((CGPoint(x: 0.618, y: 0.44), .goldenRatio))
                    styleDests.append((CGPoint(x: 0.333, y: 0.44), .ruleOfThirds))
                    styleDests.append((CGPoint(x: 0.667, y: 0.44), .ruleOfThirds))
                }

            default:
                // 1) Learned Neural Optimum from 256-box GAIC + SAMP/Charm (only when pan-before-zoom is not required)
                if !zoomSolution.requiresPanBeforeZoom, let neuralPeak = neuralField.peakBox(nearRelativeZoom: relZ) {
                    let gx = max(0.28, min(0.72, (Double(effectiveAnchor.x) - Double(neuralPeak.minX)) / max(0.05, Double(neuralPeak.width))))
                    let gy = max(0.28, min(0.72, (Double(effectiveAnchor.y) - Double(neuralPeak.minY)) / max(0.05, Double(neuralPeak.height))))
                    styleDests.append((CGPoint(x: gx, y: gy), .neuralFreeform))
                }

                // 2) Center Hero / Symmetry + Safe Portrait Eye-Line
                let headToEye = max(0.04, Double(effectiveAnchor.y - heroBox.minY) * sizingRelZ)
                let minPortraitY: Double = isFaceOnlyHero ? 0.36 : ((role == .portrait && isPortraitSensor) ? 0.33 : (role == .portrait ? 0.34 : 0.37))
                let portraitSafeY = min(0.45, max(minPortraitY, 0.07 + headToEye))
                let centerY: Double = (role == .portrait || role == .environmentalPortrait || role == .group)
                    ? portraitSafeY
                    : ((role == .flower || role == .animal) ? 0.46 : 0.50)
                let centerStyle: DirectorCompositionStyle = (role == .architecture || archSymAff > 0.032 || preferredRule == .centerSymmetry) ? .symmetry : .centerFocus
                styleDests.append((CGPoint(x: 0.50, y: centerY), centerStyle))

                if zoomSolution.requiresPanBeforeZoom {
                    // When panning before zoom, prioritize destinations close enough to center that idealZoomAfterPan fits cleanly!
                    let maxOffCenterAfterPan = max(0.0, 0.46 - 0.5 * projW)
                    if maxOffCenterAfterPan >= 0.08 {
                        let offX = min(0.118, maxOffCenterAfterPan)
                        let panStyle: DirectorCompositionStyle = {
                            if preferredRule == .lookingRoom || gazeActive { return .lookingRoom }
                            if preferredRule == .ruleOfThirds { return .ruleOfThirds }
                            if preferredRule == .goldenSpiral { return .goldenSpiral }
                            if preferredRule == .diagonal { return .diagonalDynamic }
                            if preferredRule == .negativeSpace { return .negativeSpace }
                            return .goldenRatio
                        }()
                        styleDests.append((CGPoint(x: 0.50 - offX, y: centerY), panStyle))
                        styleDests.append((CGPoint(x: 0.50 + offX, y: centerY), panStyle))
                    }
                } else {
                    if projH >= 0.80 {
                        styleDests.append((CGPoint(x: 0.50, y: Double(effectiveAnchor.y)), .centerFocus))
                    }
                    if projW >= 0.80 {
                        styleDests.append((CGPoint(x: Double(effectiveAnchor.x), y: centerY), .centerFocus))
                    }

                    let isDynamicRole = (role == .object || role == .food || role == .flower ||
                        role == .animal || role == .vehicle || role == .foliage || role == .street)
                    let allowSubtleNudge = projW >= 0.40 || sceneHints.avoid.maxAvoid >= 0.28
                    let subtleY: Double = (role == .portrait || role == .environmentalPortrait) ? portraitSafeY : 0.46
                    let thirdY: Double = (role == .portrait || role == .environmentalPortrait) ? portraitSafeY : 0.44

                    if role != .portrait && role != .environmentalPortrait && role != .group {
                        let elevY: Double = isPortraitSensor ? 0.41 : (isSquareSensor ? 0.43 : 0.44)
                        let groundY: Double = isPortraitSensor ? 0.58 : (isSquareSensor ? 0.56 : 0.55)
                        styleDests.append((CGPoint(x: 0.50, y: elevY), .elevatedCenter))
                        styleDests.append((CGPoint(x: 0.50, y: groundY), .groundedCenter))
                        if isPortraitSensor && projH < 0.48 {
                            styleDests.append((CGPoint(x: 0.50, y: 0.62), .openHeadroom))
                        }
                    }

                    if allowSubtleNudge && preferredRule == .auto {
                        let nudgeOff: Double = isSquareSensor ? 0.070 : 0.065
                        styleDests.append((CGPoint(x: 0.50 - nudgeOff, y: subtleY), .subtleBalance))
                        styleDests.append((CGPoint(x: 0.50 + nudgeOff, y: subtleY), .subtleBalance))
                    }

                    // Golden Ratio (0.382 / 0.618) & Rule of Thirds (0.333 / 0.667) — kept distinct so both compete cleanly!
                    let canPlaceOffCenter = projW < 0.62 || gazeActive || preferredRule != .auto
                    if canPlaceOffCenter {
                        styleDests.append((CGPoint(x: 0.382, y: subtleY), .goldenRatio))
                        styleDests.append((CGPoint(x: 0.618, y: subtleY), .goldenRatio))
                        styleDests.append((CGPoint(x: 0.333, y: thirdY), .ruleOfThirds))
                        styleDests.append((CGPoint(x: 0.667, y: thirdY), .ruleOfThirds))
                    }

                    // Looking Room (explicitly generated whenever gaze is active OR user selected Looking Room)
                    if gazeActive || preferredRule == .lookingRoom {
                        let lookY = (role == .portrait || role == .environmentalPortrait) ? portraitSafeY : 0.44
                        if heroGazeX > 0.04 {
                            styleDests.append((CGPoint(x: 0.382, y: lookY), .lookingRoom))
                            styleDests.append((CGPoint(x: 0.333, y: lookY), .lookingRoom))
                        } else if heroGazeX < -0.04 {
                            styleDests.append((CGPoint(x: 0.618, y: lookY), .lookingRoom))
                            styleDests.append((CGPoint(x: 0.667, y: lookY), .lookingRoom))
                        } else {
                            styleDests.append((CGPoint(x: 0.382, y: lookY), .lookingRoom))
                            styleDests.append((CGPoint(x: 0.618, y: lookY), .lookingRoom))
                        }
                    }

                    // Negative Space (enabled on BOTH portrait & landscape sensors for genuinely calm minimalist/open scenes,
                    // never firing on cluttered multi-object frames or stealing from Looking Room when gaze is active)
                    let minimalNegFit = (isMinimalist || blankMean >= 0.38) && projW <= 0.56 && projH <= 0.62
                    let openNegFit = negSpaceInfo.openness >= 0.68 && projW < 0.38 && projH < 0.48
                    let canGenerateNegSpace = (!gazeActive && sceneIsCalmForNegSpace && (minimalNegFit || openNegFit)) ||
                        preferredRule == .negativeSpace
                    if canGenerateNegSpace {
                        let negY: Double = (role == .portrait || role == .environmentalPortrait) ? portraitSafeY : (isPortraitSensor ? 0.56 : 0.46)
                        styleDests.append((CGPoint(x: 0.333, y: negY), .negativeSpace))
                        styleDests.append((CGPoint(x: 0.667, y: negY), .negativeSpace))
                        let optNeg = negSpaceInfo.optimalAnchorOffset
                        if optNeg.x.isFinite && optNeg.y.isFinite {
                            let nx = max(0.28, min(0.72, Double(optNeg.x)))
                            let ny = (role == .portrait || role == .environmentalPortrait) ? portraitSafeY : max(0.32, min(0.68, Double(optNeg.y)))
                            styleDests.append((CGPoint(x: nx, y: ny), .negativeSpace))
                        }
                    }

                    // Diagonal Dynamic (triggered by real Sobel diagonal flow OR dynamic subject role OR user selected)
                    let diagSizeOK = fullDiagFlow >= 0.46 ? (projW < 0.68 && projH < 0.68) : (projW < 0.58 && projH < 0.60)
                    if ((isDynamicRole || fullDiagFlow >= 0.44) && diagSizeOK) || preferredRule == .diagonal {
                        let diagTopY = (role == .portrait || role == .environmentalPortrait) ? portraitSafeY : 0.382
                        styleDests.append((CGPoint(x: 0.382, y: diagTopY), .diagonalDynamic))
                        styleDests.append((CGPoint(x: 0.618, y: diagTopY), .diagonalDynamic))
                        if role != .portrait && role != .environmentalPortrait {
                            styleDests.append((CGPoint(x: 0.618, y: 0.618), .diagonalDynamic))
                            styleDests.append((CGPoint(x: 0.382, y: 0.618), .diagonalDynamic))
                        }
                    }

                    // Fibonacci Golden Spiral (organic / curved focal subjects OR user selected)
                    if (isOrganicSpiralRole && projW < 0.66 && projH < 0.68) || preferredRule == .goldenSpiral {
                        let spiralTopY = (role == .portrait || role == .environmentalPortrait) ? portraitSafeY : 0.382
                        styleDests.append((CGPoint(x: 0.382, y: spiralTopY), .goldenSpiral))
                        styleDests.append((CGPoint(x: 0.618, y: spiralTopY), .goldenSpiral))
                        if role != .portrait && role != .environmentalPortrait {
                            styleDests.append((CGPoint(x: 0.382, y: 0.618), .goldenSpiral))
                            styleDests.append((CGPoint(x: 0.618, y: 0.618), .goldenSpiral))
                        }
                    }

                    // Leading Lines (any scene with real converging perspective OR street/architecture OR user selected)
                    if vpStrength >= 0.28 || preferredRule == .leadingLines {
                        let vpX = max(0.34, min(0.66, Double(resolvedVP?.point.x ?? 0.50)))
                        let vpY = max(0.32, min(0.58, Double(resolvedVP?.point.y ?? 0.44)))
                        styleDests.append((CGPoint(x: vpX, y: vpY), .leadingLines))
                        if abs(vpX - 0.50) > 0.04 {
                            styleDests.append((CGPoint(x: 0.50, y: vpY), .leadingLines))
                        }
                    }

                    // Frame-in-Frame (real geometric aperture or doorway/window cue OR user selected)
                    if apertureStrength >= 0.28 || preferredRule == .frameInFrame {
                        let apX = max(0.32, min(0.68, Double(apertureHint?.innerRect.midX ?? 0.50)))
                        let apY = (role == .portrait || role == .environmentalPortrait)
                            ? portraitSafeY
                            : max(0.32, min(0.66, Double(apertureHint?.innerRect.midY ?? 0.48)))
                        styleDests.append((CGPoint(x: apX, y: apY), .frameInFrame))
                    }
                }
            }

            for (rawDest, style) in styleDests {
                var gx = Double(rawDest.x)
                var gy = Double(rawDest.y)
                if role != .skyLandscape && role != .architecture && role != .street && role != .scene && role != .aperture && role != .indoorRoom {
                    let halfW = 0.5 * bw * relZ
                    let halfH = 0.5 * bh * relZ
                    if halfW < 0.44 { gx = max(0.05 + halfW, min(0.95 - halfW, gx)) } else { gx = 0.50 }
                    if role != .portrait && role != .environmentalPortrait {
                        if halfH < 0.44 { gy = max(0.05 + halfH, min(0.95 - halfH, gy)) } else { gy = 0.50 }
                    }
                }
                let dest = CGPoint(x: gx, y: gy)
                let solved = solveAimAndCrop(anchor: effectiveAnchor, destG: dest, relZoom: relZ, calibration: calibration)
                let clampDrift = hypot(Double(solved.actualDest.x - dest.x), Double(solved.actualDest.y - dest.y))
                if clampDrift > 0.14 && style != .centerFocus && style != .symmetry {
                    continue
                }
                candidates.append(FramingCandidate(
                    destG: solved.actualDest, zoom: z, style: style,
                    aim: solved.aim, rotation: solved.rotation, futureCalib: solved.futureCalib,
                    cropBox: solved.cropBox, isBaseline: false
                ))
            }
        }

        if candidates.isEmpty {
            let solved = solveAimAndCrop(
                anchor: effectiveAnchor,
                destG: CGPoint(x: 0.50, y: 0.46),
                relZoom: max(0.35, Double(stabilizedZoom / safeZoom)),
                calibration: calibration
            )
            candidates.append(FramingCandidate(
                destG: solved.actualDest, zoom: stabilizedZoom, style: .centerFocus,
                aim: solved.aim, rotation: solved.rotation, futureCalib: solved.futureCalib,
                cropBox: solved.cropBox, isBaseline: false
            ))
        }

        // 8. Unified Photographic Candidate Scoring
        let centerPanProbe = neuralField.hasLearnedScores ? neuralField.panProxyScore(around: CGPoint(x: 0.5, y: 0.5)) : neuralField.baseScore
        let avoid = sceneHints.avoid
        let clutterSum = avoid.left + avoid.right + avoid.top + avoid.bottom
        let rawEdgeDist = min(Double(effectiveAnchor.x), min(1.0 - Double(effectiveAnchor.x), min(Double(effectiveAnchor.y), 1.0 - Double(effectiveAnchor.y))))
        let boxMarginL = Double(heroBox.minX)
        let boxMarginR = Double(1.0 - heroBox.maxX)
        let boxMarginT = Double(heroBox.minY)
        let boxMarginB = Double(1.0 - heroBox.maxY)
        let minBoxMargin = min(boxMarginL, min(boxMarginR, min(boxMarginT, boxMarginB)))
        let heroCrampedSide = minBoxMargin < 0.055 && (abs(boxMarginL - boxMarginR) > 0.14 || abs(boxMarginT - boxMarginB) > 0.14)
        let baseVisHero = visibleFraction(heroBox, margin: 0.025)

        let skyPrefY: Double = horizonInfo.skyRich >= horizonInfo.groundRich * 0.92 ? 0.667 : 0.333
        let horizonTargetY: Double = isWaterReflection ? 0.50 : skyPrefY
        let rawHorizonOK = role != .skyLandscape || horizonInfo.horizonY.map { abs($0 - horizonTargetY) < 0.045 } ?? true
        let gaicHeadroom = neuralField.maxScore - neuralField.baseScore
        let rawGazeAlreadyAligned = !gazeActive ||
            (heroGazeX > 0 && Double(effectiveAnchor.x) >= 0.26 && Double(effectiveAnchor.x) <= 0.43) ||
            (heroGazeX < 0 && Double(effectiveAnchor.x) >= 0.57 && Double(effectiveAnchor.x) <= 0.74)
        let rawAlreadyStrong = preferredRule == .auto &&
            (zoomSolution.state == .noZoomNeeded || zoomSolution.state == .noSubject) && !zoomSolution.requiresPanBeforeZoom &&
            (gaicHeadroom < 0.025) && rawEdgeDist >= 0.27 && !heroCrampedSide && rawHorizonOK &&
            rawGazeAlreadyAligned && clutterSum < 0.28

        var bestCandidate = candidates[0]
        var bestScore = -Double.infinity

        for cand in candidates {
            let relZ = max(0.35, Double(cand.zoom / safeZoom))
            let crop = cand.cropBox
            let projHero = projectBox(
                heroBox, calibration: calibration, futureCalib: cand.futureCalib,
                rotation: cand.rotation, fallbackAim: cand.aim, relZoom: relZ
            )

            // Safety gate: never clip hero head/bust or companions when panning/zooming
            if !cand.isBaseline && role != .skyLandscape && role != .scene && role != .architecture &&
               role != .street && role != .indoorRoom && role != .aperture {
                if role == .portrait && portraitBustBox != nil {
                    if projHero.minY < -0.015 { continue }
                } else {
                    let targetVis: Double = (role == .portrait) ? 0.72 : 0.85
                    let minVis = min(targetVis, max(0.65, baseVisHero - 0.03))
                    if visibleFraction(projHero, margin: 0.02) < minVis { continue }
                }
                if !protectedBoxes.isEmpty {
                    let allProtectedOK = protectedBoxes.allSatisfy { pBox in
                        let pp = projectBox(
                            pBox, calibration: calibration, futureCalib: cand.futureCalib,
                            rotation: cand.rotation, fallbackAim: cand.aim, relZoom: relZ
                        )
                        let basePVis = visibleFraction(pBox, margin: 0.02)
                        let isBust = (portraitBustBox != nil && pBox == portraitBustBox)
                        let isSmallFace = (role == .portrait || role == .group) && pBox.height < heroBox.height * 0.65 && !isBust
                        let capReq: Double = isSmallFace ? 0.92 : (isBust ? 0.82 : ((role == .portrait && pBox == heroBox) ? 0.70 : 0.80))
                        let req = min(capReq, max(0.62, basePVis - 0.03))
                        return visibleFraction(pp, margin: 0.02) >= req
                    }
                    if !allProtectedOK { continue }
                }
            } else if !cand.isBaseline && role == .architecture, !protectedBoxes.isEmpty {
                let projArch = projectBox(
                    heroBox, calibration: calibration, futureCalib: cand.futureCalib,
                    rotation: cand.rotation, fallbackAim: cand.aim, relZoom: relZ
                )
                if heroBox.minY >= 0.025 && projArch.minY < 0.015 { continue }
            }

            // 1) Learned Neural Aesthetic Score (guides framing placement without vetoing needed zoom!)
            let rawGAIC: Double
            let effectiveGAIC: Double
            if relZ > 1.05 {
                rawGAIC = neuralField.interpolatedScore(for: crop)
                effectiveGAIC = rawGAIC
            } else {
                rawGAIC = neuralField.baseScore
                if neuralField.hasLearnedScores && !cand.isBaseline {
                    let probeDelta = max(-0.05, min(0.05, neuralField.panProxyScore(around: cand.aim) - centerPanProbe))
                    effectiveGAIC = neuralField.baseScore + 0.45 * probeDelta
                } else {
                    effectiveGAIC = neuralField.baseScore
                }
            }
            let normGAIC = neuralField.hasLearnedScores
                ? (effectiveGAIC - neuralField.minScore) / max(0.04, neuralField.maxScore - neuralField.minScore)
                : 0.5
            let gaicGainBonus: Double = (neuralField.hasLearnedScores && relZ > 1.05 && rawGAIC > neuralField.baseScore + 0.015)
                ? min(0.24, (rawGAIC - neuralField.baseScore) * 1.5)
                : 0.0

            // 2) Clutter, Edge-Obstacle & Incidental Distraction Avoidance
            // Spatial semantic zones span ~35-50% on each side, so evaluate crop clearance over 0.34 and strongly reward steering away from heavy edge clutter.
            let trimL = min(1.0, Double(crop.minX) / 0.34)
            let trimR = min(1.0, Double(1.0 - crop.maxX) / 0.34)
            let trimT = min(1.0, Double(crop.minY) / 0.34)
            let trimB = min(1.0, Double(1.0 - crop.maxY) / 0.34)
            let clutterCleared = (avoid.left * trimL + avoid.right * trimR + avoid.top * trimT + avoid.bottom * trimB) / max(1.0, clutterSum + 0.35)
            let panAwayClutter = (avoid.left * max(0.0, Double(cand.aim.x) - 0.5) +
                                  avoid.right * max(0.0, 0.5 - Double(cand.aim.x)) +
                                  avoid.top * max(0.0, Double(cand.aim.y) - 0.5) +
                                  avoid.bottom * max(0.0, 0.5 - Double(cand.aim.y))) * 3.2
            let panIntoClutter = (avoid.left * max(0.0, 0.5 - Double(cand.aim.x)) +
                                  avoid.right * max(0.0, Double(cand.aim.x) - 0.5) +
                                  avoid.top * max(0.0, 0.5 - Double(cand.aim.y)) +
                                  avoid.bottom * max(0.0, Double(cand.aim.y) - 0.5)) * 3.6
            var incidentalCleared = 0.0
            if !incidentalBounds.isEmpty && relZ > 1.05 {
                let clearedCount = incidentalBounds.filter { inc in
                    let pInc = projectBox(
                        inc, calibration: calibration, futureCalib: cand.futureCalib,
                        rotation: cand.rotation, fallbackAim: cand.aim, relZoom: relZ
                    )
                    return visibleFraction(pInc, margin: 0.0) < 0.25
                }.count
                incidentalCleared = min(0.22, Double(clearedCount) * 0.08)
            }
            let clutterScore = min(1.35, max(-0.6, 0.40 + 0.65 * clutterCleared + 0.65 * panAwayClutter + incidentalCleared - panIntoClutter))

            // 3) Scale Fidelity to 3-State Zoom Engine & Optical Switchover Quality
            let zoomMatchErr = abs(log(max(0.4, Double(cand.zoom)) / max(0.4, Double(stabilizedZoom))))
            let scaleScore = exp(-3.2 * zoomMatchErr * zoomMatchErr)
            let isHardwareLens = allowedZooms.contains { abs($0 - cand.zoom) <= 0.06 }
            let isPrimeSensorCrop = abs(cand.zoom - 1.2) <= 0.05 || abs(cand.zoom - 1.5) <= 0.05
            let optBonus = isHardwareLens ? 0.045 : (isPrimeSensorCrop ? 0.028 : 0.015)

            // 4) Context-Aware 9-Rule Composition Harmony (Symmetry, Leading Lines, Frame-in-Frame, Looking Room,
            //    Negative Space, Diagonal Flow, Golden Spiral, Golden Ratio, Rule of Thirds & Horizon)
            let evalCrop = relZ > 1.05 ? crop : CGRect(x: 0, y: 0, width: 1, height: 1)
            let viewSym = horizontalSymmetry(raster: raster, in: evalCrop)
            let cropDiagFlow = relZ > 1.05 ? diagonalFlowScore(raster: raster, in: evalCrop) : fullDiagFlow
            let distCenter = hypot(Double(cand.destG.x) - 0.5, Double(cand.destG.y) - 0.5)
            let leftOpen = 1.0 - halfDepthMean(leftHalf: true, raster: raster, in: evalCrop, splitX: Double(effectiveAnchor.x))
            let rightOpen = 1.0 - halfDepthMean(leftHalf: false, raster: raster, in: evalCrop, splitX: Double(effectiveAnchor.x))
            let torqueBal = (role == .skyLandscape && relZ <= 1.05)
                ? visualBalanceScore(raster: raster, in: evalCrop, aim: CGPoint(x: 0.5, y: 0.5), relZoom: 1.0)
                : visualBalanceScore(raster: raster, in: evalCrop, aim: cand.aim, relZoom: relZ)
            let destEdge = min(Double(cand.destG.x), min(1.0 - Double(cand.destG.x), min(Double(cand.destG.y), 1.0 - Double(cand.destG.y))))
            let edgePen = max(0.0, (0.22 - destEdge) * 2.2)

            let projMinMargin = min(Double(projHero.minX), min(Double(1.0 - projHero.maxX), min(Double(projHero.minY), Double(1.0 - projHero.maxY))))
            let edgeRelief = (heroCrampedSide && !cand.isBaseline)
                ? max(0.0, min(0.28, (projMinMargin - minBoxMargin) * 1.4))
                : 0.0

            var styleFit = 0.40 * torqueBal + edgeRelief - edgePen
            let placedLeft = Double(cand.destG.x) < 0.48
            let openMatch = placedLeft ? (rightOpen - leftOpen) : (leftOpen - rightOpen)

            switch role {
            case .skyLandscape:
                if isWaterReflection && abs(Double(cand.destG.y) - 0.50) < 0.04 {
                    styleFit += 0.54
                } else {
                    let dy = Double(cand.destG.y) - skyPrefY
                    let weight = isWaterReflection ? 0.36 : 0.46
                    styleFit += weight * exp(-16.0 * dy * dy)
                }
                if cand.style == .leadingLines && vpStrength >= 0.30 {
                    styleFit += 0.28 * min(1.0, vpStrength)
                } else if cand.style == .negativeSpace && negSpaceStrength >= 0.46 {
                    styleFit += 0.22 * min(1.0, negSpaceStrength)
                } else if cand.style == .diagonalDynamic && cropDiagFlow >= 0.46 {
                    styleFit += 0.24 * min(1.0, (cropDiagFlow - 0.32) / 0.42)
                } else if cand.style == .goldenRatio && effectiveAnchor.x != 0.50 {
                    styleFit += 0.14
                }
            case .aperture:
                styleFit += 0.42 * exp(-12.0 * distCenter * distCenter)
                if cand.style == .frameInFrame {
                    styleFit += 0.24
                }
            case .indoorRoom:
                styleFit += 0.36 * exp(-12.0 * distCenter * distCenter)
                if cand.style == .leadingLines && vpStrength >= 0.30 {
                    styleFit += 0.28 * min(1.0, vpStrength)
                } else if cand.style == .frameInFrame && apertureStrength >= 0.30 {
                    styleFit += 0.26 * min(1.0, apertureStrength)
                }
            default:
                if gazeActive {
                    let wantLeft = heroGazeX > 0
                    let idealGazeX = wantLeft ? 0.382 : 0.618
                    let dxGaze = Double(cand.destG.x) - idealGazeX
                    let gazeGood = wantLeft ? (Double(cand.destG.x) < 0.44) : (Double(cand.destG.x) > 0.56)
                    let gazeWrong = wantLeft ? (Double(cand.destG.x) > 0.52) : (Double(cand.destG.x) < 0.48)
                    if gazeGood {
                        styleFit += 0.36 + 0.12 * exp(-36.0 * dxGaze * dxGaze)
                        if cand.style == .lookingRoom { styleFit += 0.22 }
                    } else if gazeWrong {
                        styleFit -= 0.26
                    } else {
                        styleFit += 0.08
                    }
                }

                // Spatial balance & openness merit
                if distCenter < 0.085 {
                    let symStructuralGate: Double = (role == .architecture || isWaterReflection || archSymAff > 0.032)
                        ? 1.0
                        : max(0.18, 1.0 - 0.80 * blankMean)
                    var centerMerit = 0.40 * max(0.0, viewSym - 0.40) * symStructuralGate
                    if archSymAff > 0.032 { centerMerit += 0.18 }
                    if isMinimalist && bw * relZ >= 0.50 { centerMerit += 0.12 }
                    if bw * relZ >= 0.58 { centerMerit += 0.14 }
                    if role == .group || role == .architecture { centerMerit += 0.16 }
                    if zoomSolution.requiresPanBeforeZoom { centerMerit += 0.20 }
                    if isSquareSensor { centerMerit += 0.06 }
                    styleFit += centerMerit
                } else {
                    let openWeight = (role == .vehicle && bw >= bh * 1.25) ? 0.34 : 0.26
                    styleFit += openWeight * max(-0.22, min(0.45, openMatch * 2.2))
                    if bw * relZ < 0.46 && bh * relZ < 0.56 {
                        styleFit += 0.08
                    }
                }

                // Evidence-gated context scoring across all 9 photographic rules (eliminates lazy Rule-of-Thirds bias!)
                switch cand.style {
                case .frameInFrame:
                    if apertureStrength >= 0.28 {
                        styleFit += 0.34 * min(1.0, apertureStrength)
                    }
                case .leadingLines:
                    if vpStrength >= 0.28 {
                        let envBoost: Double = (role == .street || role == .architecture) ? 0.12 : 0.0
                        styleFit += 0.32 * min(1.0, vpStrength) + envBoost
                    }
                case .negativeSpace, .openHeadroom:
                    let minimalNegFit = (isMinimalist || blankMean >= 0.38) && bw * relZ <= 0.56 && bh * relZ <= 0.62
                    let openNegFit = negSpaceInfo.openness >= 0.68 && bw * relZ < 0.38 && bh * relZ < 0.48
                    let trueNegSpaceContext = !gazeActive && sceneIsCalmForNegSpace && (minimalNegFit || openNegFit)
                    if trueNegSpaceContext && negSpaceStrength >= 0.42 {
                        let dirAlignment = max(0.0, openMatch * 1.5)
                        styleFit += 0.34 * min(1.0, negSpaceStrength) + 0.08 * min(1.0, dirAlignment)
                    }
                case .diagonalDynamic:
                    if cropDiagFlow >= 0.44 {
                        styleFit += 0.34 * min(1.0, (cropDiagFlow - 0.32) / 0.40)
                    } else if (role == .vehicle || role == .animal || role == .street) && bw * relZ < 0.50 {
                        styleFit += 0.12
                    }
                case .goldenSpiral:
                    if isOrganicSpiralRole && bw * relZ < 0.64 && distCenter >= 0.11 {
                        let organicBoost: Double = (role == .flower || role == .food || role == .foliage) ? 0.22 : 0.12
                        styleFit += organicBoost + 0.10 * max(0.0, min(1.0, openMatch * 1.8))
                    }
                case .goldenRatio:
                    if distCenter >= 0.09 && bw * relZ < 0.58 {
                        let goldenBase: Double = (role == .portrait || role == .environmentalPortrait || role == .object || role == .animal) ? 0.14 : 0.10
                        styleFit += goldenBase
                    }
                case .ruleOfThirds, .lowHorizonSky, .highHorizonGround:
                    if horizonInfo.horizonY != nil {
                        styleFit += 0.16
                    } else if role == .street || role == .environmentalPortrait {
                        styleFit += 0.09
                    } else {
                        styleFit += 0.04
                    }
                case .symmetry:
                    if archSymAff > 0.032 || isWaterReflection {
                        styleFit += 0.24
                    } else if viewSym >= 0.56 {
                        styleFit += 0.16
                    }
                default:
                    break
                }
            }

            // Explicit user rule priority from Settings -> Bố cục & Khung ngắm (respects safety gates above)
            if preferredRule != .auto {
                if preferredRule.matches(cand.style) {
                    styleFit += 0.52
                } else if !cand.isBaseline {
                    styleFit -= 0.08
                }
            }

            // 5) Ergonomic Pan Economy & Anti-Joint-Amputation guard
            let shift = hypot(Double(cand.aim.x) - 0.5, Double(cand.aim.y) - 0.5)
            let gentleSweepEconomy = (!cand.isBaseline && abs(heroGazeX) < 0.14 && clutterSum < 0.30 && !heroCrampedSide)
                ? (-0.032 * shift)
                : 0.0
            let keepBonus = cand.isBaseline
                ? (rawAlreadyStrong ? 0.055 : -0.055)
                : (-0.020 * max(0.0, shift - 0.28) + gentleSweepEconomy)

            let ankleCutPen: Double = (!cand.isBaseline && role == .portrait && !isFaceOnlyHero &&
                                       heroBox.maxY <= 0.96 && projHero.maxY > 0.965 && projHero.maxY < 1.075)
                ? 0.075
                : 0.0

            let projFill = Double(projHero.width * projHero.height)
            let breathingPen: Double = (!cand.isBaseline && cand.zoom > safeZoom * 1.05 &&
                                        projFill > 0.64 &&
                                        role != .portrait && role != .environmentalPortrait &&
                                        role != .group && role != .architecture)
                ? 0.08 * min(1.0, (projFill - 0.64) / 0.26)
                : 0.0

            let neuralWeight = neuralField.hasLearnedScores ? 0.30 : 0.0
            let totalScore = neuralWeight * normGAIC +
                gaicGainBonus +
                0.18 * clutterScore +
                0.28 * scaleScore +
                0.24 * styleFit +
                optBonus + keepBonus - breathingPen - ankleCutPen

            if totalScore > bestScore {
                bestScore = totalScore
                bestCandidate = cand
            }
        }

        // 9. Finalize chosen 3D ray (with optional temporal destination smoothing), style & guidance explanation
        let finalZoom = bestCandidate.zoom
        let rawDest = bestCandidate.destG
        let smoothedDest: CGPoint
        let finalAim: CGPoint
        let finalRotation: simd_quatd
        if enableTemporalHysteresis && !bestCandidate.isBaseline {
            let targetDest = DirectorTemporalState.shared.smoothDestination(
                proposedDest: rawDest, anchor: effectiveAnchor, role: role, now: now
            )
            let reSolved = solveAimAndCrop(
                anchor: effectiveAnchor,
                destG: targetDest,
                relZoom: max(0.35, Double(finalZoom / safeZoom)),
                calibration: calibration
            )
            smoothedDest = reSolved.actualDest
            finalAim = reSolved.aim
            finalRotation = reSolved.rotation
        } else {
            smoothedDest = rawDest
            finalAim = bestCandidate.aim
            let finalAimDeviceRay = calibration.deviceRay(at: finalAim)
            finalRotation = simd_quatd(from: forward, to: finalAimDeviceRay)
        }
        let aimWorldRay = safePose.act(calibration.deviceRay(at: finalAim))

        if enableTemporalHysteresis {
            DirectorTemporalState.shared.commit(
                heroBounds: heroBox, domain: heroDomain, anchor: effectiveAnchor,
                dest: smoothedDest, role: role, zoom: finalZoom,
                zoomState: zoomSolution.state, now: now
            )
        }

        let aimShift = hypot(Double(finalAim.x - 0.5), Double(finalAim.y - 0.5))
        let zoomChanged = abs(finalZoom - safeZoom) >= 0.10
        let preservesOriginal = !zoomSolution.requiresPanBeforeZoom &&
            (bestCandidate.isBaseline || (aimShift < 0.028 && !zoomChanged))

        let resolvedStyle: DirectorCompositionStyle = {
            if bestCandidate.isBaseline && preservesOriginal && preferredRule == .auto { return .keepNatural }
            if preferredRule != .auto && preferredRule.matches(bestCandidate.style) {
                return bestCandidate.style
            }
            if bestCandidate.style == .neuralFreeform || bestCandidate.style == .subtleBalance {
                let dCenter = hypot(Double(smoothedDest.x) - 0.5, Double(smoothedDest.y) - 0.5)
                let sym = horizontalSymmetry(raster: raster)
                if dCenter < 0.075 {
                    return (sym >= 0.58 || role == .architecture || role == .indoorRoom) ? .symmetry : .centerFocus
                }
                if gazeActive {
                    let wantLeft = heroGazeX > 0
                    if (wantLeft && Double(smoothedDest.x) < 0.46) || (!wantLeft && Double(smoothedDest.x) > 0.54) {
                        return .lookingRoom
                    }
                }
                if apertureStrength >= 0.32 { return .frameInFrame }
                if vpStrength >= 0.34 && (role == .street || role == .architecture) { return .leadingLines }
                if !gazeActive && negSpaceStrength >= 0.50 && bw < 0.46 && bh < 0.58 && (isMinimalist || blankMean >= 0.38) { return .negativeSpace }
                if fullDiagFlow >= 0.48 && abs(Double(smoothedDest.x) - 0.5) > 0.08 && abs(Double(smoothedDest.y) - 0.5) > 0.08 {
                    return .diagonalDynamic
                }
                let distGoldenX = min(abs(Double(smoothedDest.x) - 0.382), abs(Double(smoothedDest.x) - 0.618))
                let distThirdsX = min(abs(Double(smoothedDest.x) - 0.333), abs(Double(smoothedDest.x) - 0.667))
                if isOrganicSpiralRole && abs(Double(smoothedDest.y) - 0.5) > 0.08 && distGoldenX <= distThirdsX + 0.025 {
                    return .goldenSpiral
                }
                if distGoldenX <= distThirdsX + 0.02 {
                    return .goldenRatio
                }
                return horizonInfo.horizonY != nil ? .ruleOfThirds : .goldenRatio
            }
            return bestCandidate.style
        }()

        let usesCenter = abs(Double(smoothedDest.x) - 0.50) < 0.065 && abs(Double(smoothedDest.y) - 0.50) < 0.085
        let explanation = buildExplanation(
            role: role,
            localizedLabel: heroLocalized,
            destG: smoothedDest,
            zoom: finalZoom,
            currentZoom: safeZoom,
            style: resolvedStyle,
            horizonY: horizonInfo.horizonY,
            zoomState: zoomSolution.state,
            requiresPanBeforeZoom: zoomSolution.requiresPanBeforeZoom,
            idealZoomAfterPan: zoomSolution.idealZoomAfterPan
        )

        // Update final trace's predictedPostZoomFrame to match the exact solved post-alignment crop box
        let finalPredictedFrame: CGRect = {
            if zoomSolution.requiresPanBeforeZoom {
                return resolvedZoomTrace.predictedPostZoomFrame
            }
            if finalZoom > safeZoom + 0.08 {
                let relZ = max(1.0, Double(finalZoom / safeZoom))
                let span = CGFloat(min(1.0, 1.0 / relZ))
                let vx0 = max(0.0, min(1.0 - span, finalAim.x - span * 0.5))
                let vy0 = max(0.0, min(1.0 - span, finalAim.y - span * 0.5))
                return CGRect(x: vx0, y: vy0, width: span, height: span)
            }
            return resolvedZoomTrace.predictedPostZoomFrame
        }()
        let finalZoomTrace = ZoomDecisionTrace(
            state: resolvedZoomTrace.state,
            reasonCode: resolvedZoomTrace.reasonCode,
            subjectFill: resolvedZoomTrace.subjectFill,
            projectedFill: resolvedZoomTrace.projectedFill,
            idealFill: resolvedZoomTrace.idealFill,
            clutterBefore: resolvedZoomTrace.clutterBefore,
            clutterAfter: resolvedZoomTrace.clutterAfter,
            clutterRemoved: resolvedZoomTrace.clutterRemoved,
            distractorBoxes: resolvedZoomTrace.distractorBoxes,
            partialEdgeCutsBefore: resolvedZoomTrace.partialEdgeCutsBefore,
            partialEdgeCutsAfter: resolvedZoomTrace.partialEdgeCutsAfter,
            baselineScore: resolvedZoomTrace.baselineScore,
            bestScore: resolvedZoomTrace.bestScore,
            scoreGain: resolvedZoomTrace.scoreGain,
            immediateSafeZoom: finalZoom,
            postPanZoom: zoomSolution.idealZoomAfterPan,
            centerCropMaxZoom: zoomSolution.centerCropMaxZoom,
            upscaleCeiling: resolvedZoomTrace.upscaleCeiling,
            predictedPostZoomFrame: finalPredictedFrame,
            candidates: resolvedZoomTrace.candidates
        )

        return DirectorDecision(
            role: role,
            heroLabel: heroLabel,
            heroLocalizedLabel: heroLocalized,
            heroBounds: heroBox,
            heroAnchor: effectiveAnchor,
            destinationPoint: smoothedDest,
            aimPointInSource: finalAim,
            aimWorldRay: aimWorldRay,
            rotation: finalRotation,
            recommendedZoom: finalZoom,
            confidence: max(0.38, min(0.98, heroConf)),
            usesCenter: usesCenter,
            preservesOriginalFrame: preservesOriginal,
            ruleName: resolvedStyle.rawValue,
            compositionStyle: resolvedStyle,
            explanation: explanation,
            detectedHorizonY: horizonInfo.horizonY,
            zoomState: zoomSolution.state,
            idealZoomAfterPan: zoomSolution.idealZoomAfterPan,
            centerCropMaxZoom: zoomSolution.centerCropMaxZoom,
            requiresPanBeforeZoom: zoomSolution.requiresPanBeforeZoom,
            centerCropVisibleFrame: centerCropFrame(currentZoom: safeZoom, targetZoom: finalZoom),
            subjectFillMetric: zoomSolution.measuredFill,
            targetFillMetric: zoomSolution.spec.idealFill,
            allDetections: fused,
            zoomTrace: finalZoomTrace
        )
    }

    // MARK: - 3D Geometry & Projection Helpers

    private static func solveAimAndCrop(
        anchor: CGPoint,
        destG: CGPoint,
        relZoom: Double,
        calibration: TrackingCalibration
    ) -> (
        aim: CGPoint,
        actualDest: CGPoint,
        aimDeviceRay: SIMD3<Double>,
        rotation: simd_quatd,
        futureCalib: TrackingCalibration,
        cropBox: CGRect
    ) {
        let futureCalib = TrackingCalibration(
            fx: calibration.fx * relZoom,
            fy: calibration.fy * relZoom,
            cx: calibration.cx,
            cy: calibration.cy,
            aspect: calibration.aspect,
            isMeasured: calibration.isMeasured
        )
        let targetRay = futureCalib.deviceRay(at: destG)
        let sourceRay = calibration.deviceRay(at: anchor)
        let solvedRotation = simd_quatd(from: targetRay, to: sourceRay)
        let rawAimProj = calibration.project(deviceRay: solvedRotation.act(forward))

        let panMinX: CGFloat
        let panMaxX: CGFloat
        let panMinY: CGFloat
        let panMaxY: CGFloat
        if relZoom <= 1.05 {
            let aspect = calibration.aspect.isFinite && calibration.aspect > 0.1 ? calibration.aspect : 0.75
            if aspect < 0.88 {
                panMinX = 0.24; panMaxX = 0.76
                panMinY = 0.18; panMaxY = 0.82
            } else if aspect > 1.12 {
                panMinX = 0.18; panMaxX = 0.82
                panMinY = 0.24; panMaxY = 0.76
            } else {
                panMinX = 0.22; panMaxX = 0.78
                panMinY = 0.22; panMaxY = 0.78
            }
        } else {
            let halfSensorSpan = CGFloat(0.5 / relZoom)
            let lo = max(0.16, min(0.45, halfSensorSpan))
            let hi = min(0.84, max(0.55, 1.0 - halfSensorSpan))
            panMinX = lo; panMaxX = hi
            panMinY = lo; panMaxY = hi
        }

        let clampedX: CGFloat
        let clampedY: CGFloat
        if rawAimProj.isInFront && rawAimProj.point.x.isFinite && rawAimProj.point.y.isFinite {
            clampedX = min(panMaxX, max(panMinX, rawAimProj.point.x))
            clampedY = min(panMaxY, max(panMinY, rawAimProj.point.y))
        } else {
            clampedX = 0.5
            clampedY = 0.5
        }
        let finalAim = CGPoint(x: clampedX, y: clampedY)
        let aimRay = calibration.deviceRay(at: finalAim)
        let finalRot = simd_quatd(from: forward, to: aimRay)
        let actualProj = futureCalib.project(deviceRay: finalRot.inverse.act(sourceRay))
        let actualDest: CGPoint = (actualProj.isInFront && actualProj.point.x.isFinite && actualProj.point.y.isFinite)
            ? actualProj.point
            : destG

        let cropBox: CGRect
        if relZoom < 0.95 {
            cropBox = CGRect(x: 0, y: 0, width: 1, height: 1)
        } else if relZoom <= 1.05 {
            let vx0 = max(CGFloat(0.0), finalAim.x - 0.5)
            let vy0 = max(CGFloat(0.0), finalAim.y - 0.5)
            let vx1 = min(CGFloat(1.0), finalAim.x + 0.5)
            let vy1 = min(CGFloat(1.0), finalAim.y + 0.5)
            cropBox = CGRect(x: vx0, y: vy0, width: max(0.15, vx1 - vx0), height: max(0.15, vy1 - vy0))
        } else {
            let visW = CGFloat(min(1.0, 1.0 / max(0.35, relZoom)))
            let visH = visW
            let vx0 = max(0.0, min(1.0 - visW, finalAim.x - visW * 0.5))
            let vy0 = max(0.0, min(1.0 - visH, finalAim.y - visH * 0.5))
            cropBox = CGRect(x: vx0, y: vy0, width: visW, height: visH)
        }
        return (finalAim, actualDest, aimRay, finalRot, futureCalib, cropBox)
    }

    private static func projectBox(
        _ box: CGRect,
        calibration: TrackingCalibration,
        futureCalib: TrackingCalibration,
        rotation: simd_quatd,
        fallbackAim: CGPoint,
        relZoom: Double
    ) -> CGRect {
        if calibration.isValid && futureCalib.isValid {
            let corners = [
                CGPoint(x: box.minX, y: box.minY),
                CGPoint(x: box.maxX, y: box.minY),
                CGPoint(x: box.minX, y: box.maxY),
                CGPoint(x: box.maxX, y: box.maxY)
            ]
            let invRot = rotation.inverse
            let projected = corners.map { futureCalib.project(deviceRay: invRot.act(calibration.deviceRay(at: $0))) }
            if projected.allSatisfy({ $0.isInFront && $0.point.x.isFinite && $0.point.y.isFinite }),
               let minX = projected.map(\.point.x).min(),
               let maxX = projected.map(\.point.x).max(),
               let minY = projected.map(\.point.y).min(),
               let maxY = projected.map(\.point.y).max() {
                return CGRect(x: minX, y: minY, width: max(1e-4, maxX - minX), height: max(1e-4, maxY - minY))
            }
        }
        let z = CGFloat(relZoom)
        let nx0 = 0.5 + (box.minX - fallbackAim.x) * z
        let ny0 = 0.5 + (box.minY - fallbackAim.y) * z
        return CGRect(x: nx0, y: ny0, width: box.width * z, height: box.height * z)
    }

    private static func visibleFraction(_ rect: CGRect, margin: CGFloat) -> Double {
        let area = Double(max(1e-6, rect.width * rect.height))
        let safeBounds = CGRect(x: margin, y: margin, width: max(0.01, 1.0 - 2 * margin), height: max(0.01, 1.0 - 2 * margin))
        let inter = rect.intersection(safeBounds)
        guard !inter.isNull, !inter.isEmpty else { return 0.0 }
        return Double(inter.width * inter.height) / area
    }

    // MARK: - Deduplication & Spatial Evidence Helpers

    private static func deduplicate(_ detections: [DirectorDetection]) -> [DirectorDetection] {
        // Drop pre-synthesized group union boxes so group vs solo portrait resolution is always computed cleanly from deduplicated individuals.
        let individuals = detections.filter { !$0.isGroup }
        let compactMasks = individuals.filter {
            $0.domain == .foregroundMask && $0.area <= 0.72 &&
            !isBottomStrip($0.boundingBox, center: $0.center) && !isSideWall($0.boundingBox)
        }
        var nonMasks = individuals.filter { $0.domain != .foregroundMask }
        for i in nonMasks.indices {
            let nm = nonMasks[i]
            if nm.domain == .backgroundSurface || nm.domain == .wideNature { continue }
            for m in compactMasks {
                let iou = rectIoU(nm.boundingBox, m.boundingBox)
                if iou >= 0.45 {
                    let boostedConf = min(0.95, nm.confidence + 0.08 * iou)
                    let mergedAnchor = nm.anchor ?? m.anchor
                    var mergedBox = nm.boundingBox
                    if iou >= 0.58 && m.area < nm.area {
                        let x0 = 0.60 * nm.boundingBox.minX + 0.40 * m.boundingBox.minX
                        let y0 = 0.60 * nm.boundingBox.minY + 0.40 * m.boundingBox.minY
                        let x1 = 0.60 * nm.boundingBox.maxX + 0.40 * m.boundingBox.maxX
                        let y1 = 0.60 * nm.boundingBox.maxY + 0.40 * m.boundingBox.maxY
                        mergedBox = CGRect(x: x0, y: y0, width: max(0.015, x1 - x0), height: max(0.015, y1 - y0))
                    }
                    nonMasks[i] = DirectorDetection(
                        label: nm.label, localizedLabel: nm.localizedLabel,
                        boundingBox: mergedBox, anchor: mergedAnchor,
                        confidence: boostedConf, domain: nm.domain,
                        gazeX: nm.gazeX, isGroup: false,
                        isAttentionOnly: nm.isAttentionOnly,
                        companionBounds: nm.companionBounds, faceBounds: nm.faceBounds
                    )
                    break
                }
            }
        }
        let monumentDets = nonMasks.filter {
            $0.confidence >= 0.35 && (
                $0.domain == .architecture ||
                ["monument", "statue", "sculpture", "tower", "tượng đài", "bức tượng", "điêu khắc"].contains($0.label.lowercased())
            )
        }
        if !monumentDets.isEmpty {
            nonMasks.removeAll { det in
                let lbl = det.label.lowercased()
                guard (lbl == "tie" || lbl == "cà vạt") && det.area >= 0.10 else { return false }
                return monumentDets.contains { rectIoU(det.boundingBox, $0.boundingBox) >= 0.45 }
            }
        }
        let ordered = nonMasks.sorted { $0.confidence > $1.confidence } +
            compactMasks.sorted { $0.confidence > $1.confidence }
        var kept: [DirectorDetection] = []
        kept.reserveCapacity(ordered.count)
        for d in ordered {
            if let idx = kept.firstIndex(where: { existing in
                let iou = rectIoU(d.boundingBox, existing.boundingBox)
                if iou > 0.46 {
                    if d.label.lowercased() == existing.label.lowercased() { return true }
                    if d.domain == existing.domain && d.domain != .object { return true }
                    if d.domain == .foregroundMask && existing.domain != .foregroundMask { return true }
                }
                // Merge upper-body + full-body boxes on the same person or duplicate pet boxes across YOLO12s/YOLOE/Vision
                if (d.domain == .human && existing.domain == .human) ||
                   (d.domain == .animal && existing.domain == .animal && d.localizedLabel == existing.localizedLabel) {
                    let cont = rectContainment(d.boundingBox, inside: existing.boundingBox)
                    let maxW = max(d.boundingBox.width, existing.boundingBox.width)
                    let alignedX = abs(d.boundingBox.midX - existing.boundingBox.midX) <= 0.22 * maxW
                    if cont >= 0.68 && alignedX {
                        if let fA = d.faceBounds.first, let fB = existing.faceBounds.first,
                           rectIoU(fA, fB) < 0.20 {
                            return false
                        }
                        return true
                    }
                }
                return false
            }) {
                let prev = kept[idx]
                let mergedAnchor = prev.anchor ?? d.anchor
                let mergedGaze = abs(prev.gazeX) >= 0.05 ? prev.gazeX : d.gazeX
                let mergedFaces = prev.faceBounds.isEmpty ? d.faceBounds : prev.faceBounds
                let mergedCompanions = prev.companionBounds.isEmpty ? d.companionBounds : prev.companionBounds
                let mergedBounds: CGRect
                if prev.domain == .human && d.domain == .human && rectIoU(prev.boundingBox, d.boundingBox) >= 0.30 {
                    mergedBounds = prev.boundingBox.union(d.boundingBox)
                } else {
                    mergedBounds = prev.boundingBox
                }
                kept[idx] = DirectorDetection(
                    label: prev.label,
                    localizedLabel: prev.localizedLabel,
                    boundingBox: mergedBounds,
                    anchor: mergedAnchor,
                    confidence: prev.confidence,
                    domain: prev.domain,
                    gazeX: mergedGaze,
                    isGroup: false,
                    isAttentionOnly: prev.isAttentionOnly && d.isAttentionOnly,
                    companionBounds: mergedCompanions,
                    faceBounds: mergedFaces
                )
            } else {
                kept.append(d)
            }
        }
        return kept
    }

    private static func rectIoU(_ a: CGRect, _ b: CGRect) -> Double {
        let inter = a.intersection(b)
        guard !inter.isNull, !inter.isEmpty else { return 0.0 }
        let ia = Double(inter.width * inter.height)
        let ua = Double(a.width * a.height + b.width * b.height) - ia
        return ua > 1e-6 ? ia / ua : 0.0
    }

    private static func rectContainment(_ a: CGRect, inside b: CGRect) -> Double {
        let inter = a.intersection(b)
        guard !inter.isNull, !inter.isEmpty else { return 0.0 }
        let ia = Double(inter.width * inter.height)
        let minA = max(1e-6, min(Double(a.width * a.height), Double(b.width * b.height)))
        return ia / minA
    }

    private static func unionRects(_ rects: [CGRect]) -> CGRect {
        guard var acc = rects.first else { return CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5) }
        for r in rects.dropFirst() { acc = acc.union(r) }
        return acc
    }

    private static func isBottomStrip(_ rect: CGRect, center: CGPoint) -> Bool {
        (rect.maxY >= 0.96 && center.y > 0.78 && rect.width > 0.45) ||
        (rect.maxY >= 0.90 && rect.width >= 0.88 && center.y > 0.60)
    }

    private static func isSideWall(_ rect: CGRect) -> Bool {
        let touchesLR = rect.minX <= 0.025 || rect.maxX >= 0.975
        return touchesLR && ((rect.height >= 0.65 && rect.width <= 0.42) || (rect.height >= 0.32 && rect.width <= 0.14))
    }

    /// Rejects tiny corner/border debris slivers while preserving genuine edge subjects & clipped main subjects.
    private static func isEdgeSliver(_ rect: CGRect, domain: DirectorSubjectDomain, hasFace: Bool) -> Bool {
        if domain == .face || hasFace { return false }
        let area = Double(max(0, rect.width) * max(0, rect.height))
        let dAim = hypot(Double(rect.midX) - 0.50, Double(rect.midY) - 0.48)
        let touchesLR = rect.minX <= 0.025 || rect.maxX >= 0.975
        let touchesTB = rect.minY <= 0.025 || rect.maxY >= 0.975
        guard touchesLR || touchesTB else { return false }
        if touchesLR && touchesTB && area < 0.045 && dAim > 0.36 { return true }
        if (rect.minX <= 0.015 || rect.maxX >= 0.985) && rect.width < 0.075 && area < 0.035 && domain != .human && domain != .animal {
            return true
        }
        if (rect.minY <= 0.015 || rect.maxY >= 0.985) && rect.height < 0.085 && area < 0.035 {
            return true
        }
        return false
    }

    private static func meanDepth(in rect: CGRect, raster: CompositionRaster) -> Double {
        guard raster.side > 0, raster.foregroundDepth.count == raster.side * raster.side else { return 0.5 }
        let s = raster.side
        let x0 = max(0, min(s - 1, Int(Double(rect.minX) * Double(s))))
        let x1 = max(x0 + 1, min(s, Int(ceil(Double(rect.maxX) * Double(s)))))
        let y0 = max(0, min(s - 1, Int(Double(rect.minY) * Double(s))))
        let y1 = max(y0 + 1, min(s, Int(ceil(Double(rect.maxY) * Double(s)))))
        var sum = 0.0
        var count = 0
        for y in y0..<y1 {
            let row = y * s
            for x in x0..<x1 {
                sum += raster.foregroundDepth[row + x]
                count += 1
            }
        }
        return count > 0 ? sum / Double(count) : 0.5
    }

    private static func halfDepthMean(leftHalf: Bool, raster: CompositionRaster, in crop: CGRect, splitX: Double) -> Double {
        guard raster.side > 1, raster.foregroundDepth.count == raster.side * raster.side else { return 0.5 }
        let s = raster.side
        let cMinX = max(0, min(s - 2, Int(Double(crop.minX) * Double(s))))
        let cMaxX = max(cMinX + 2, min(s, Int(ceil(Double(crop.maxX) * Double(s)))))
        let cMinY = max(0, min(s - 1, Int(Double(crop.minY) * Double(s))))
        let cMaxY = max(cMinY + 1, min(s, Int(ceil(Double(crop.maxY) * Double(s)))))
        let midX = max(cMinX + 1, min(cMaxX - 1, Int(splitX * Double(s))))
        let x0 = leftHalf ? cMinX : midX
        let x1 = leftHalf ? midX : cMaxX
        guard x1 > x0 else { return 0.5 }
        var sum = 0.0
        var count = 0
        for y in cMinY..<cMaxY {
            let row = y * s
            for x in x0..<x1 {
                sum += raster.foregroundDepth[row + x]
                count += 1
            }
        }
        return count > 0 ? sum / Double(count) : 0.5
    }

    private static func horizontalSymmetry(raster: CompositionRaster, in crop: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) -> Double {
        guard raster.side > 4, raster.luminance.count == raster.side * raster.side else { return 0.0 }
        let s = raster.side
        let x0 = max(0, min(s - 4, Int(Double(crop.minX) * Double(s))))
        let x1 = max(x0 + 4, min(s, Int(ceil(Double(crop.maxX) * Double(s)))))
        let y0 = max(0, min(s - 2, Int(Double(crop.minY) * Double(s))))
        let y1 = max(y0 + 2, min(s, Int(ceil(Double(crop.maxY) * Double(s)))))
        let w = x1 - x0
        let half = w / 2
        guard half >= 2 else { return 0.0 }
        var diffSum = 0.0
        var count = 0
        for y in y0..<y1 {
            let row = y * s
            for dx in 0..<half {
                let l = raster.luminance[row + x0 + dx]
                let r = raster.luminance[row + (x1 - 1 - dx)]
                diffSum += abs(l - r)
                count += 1
            }
        }
        let meanDiff = count > 0 ? diffSum / Double(count) : 1.0
        return max(0.0, min(1.0, 1.0 - meanDiff * 2.1))
    }

    /// Measures ratio of diagonal edge energy (~45° / 135°) to total edge energy inside `crop` using precomputed Sobel angles.
    private static func diagonalFlowScore(
        raster: CompositionRaster,
        in crop: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    ) -> Double {
        let n = raster.side * raster.side
        guard raster.side > 4, raster.edges.count == n, raster.edgeAngles.count == n else { return 0.0 }
        let s = raster.side
        let x0 = max(0, min(s - 2, Int(Double(crop.minX) * Double(s))))
        let x1 = max(x0 + 2, min(s, Int(ceil(Double(crop.maxX) * Double(s)))))
        let y0 = max(0, min(s - 2, Int(Double(crop.minY) * Double(s))))
        let y1 = max(y0 + 2, min(s, Int(ceil(Double(crop.maxY) * Double(s)))))
        var diagW = 0.0
        var orthoW = 0.0
        for y in y0..<y1 {
            let row = y * s
            for x in x0..<x1 {
                let idx = row + x
                let mag = raster.edges[idx]
                guard mag > 0.06 else { continue }
                var a = abs(raster.edgeAngles[idx]).truncatingRemainder(dividingBy: Double.pi)
                if a > Double.pi * 0.5 { a = Double.pi - a }
                let diagFactor = pow(sin(2.0 * a), 2.0)
                diagW += mag * diagFactor
                orthoW += mag * (1.0 - diagFactor)
            }
        }
        let total = diagW + orthoW
        guard total > 0.25 else { return 0.0 }
        return max(0.0, min(1.0, diagW / total))
    }

    private static func visualBalanceScore(
        raster: CompositionRaster,
        in crop: CGRect,
        aim: CGPoint = CGPoint(x: 0.5, y: 0.5),
        relZoom: Double = 1.0
    ) -> Double {
        guard raster.side > 4, raster.edges.count == raster.side * raster.side,
              raster.foregroundDepth.count == raster.side * raster.side else { return 0.5 }
        let s = raster.side
        let x0 = max(0, min(s - 2, Int(Double(crop.minX) * Double(s))))
        let x1 = max(x0 + 2, min(s, Int(ceil(Double(crop.maxX) * Double(s)))))
        let y0 = max(0, min(s - 2, Int(Double(crop.minY) * Double(s))))
        let y1 = max(y0 + 2, min(s, Int(ceil(Double(crop.maxY) * Double(s)))))
        let invS = 1.0 / Double(s)
        let ax = Double(aim.x)
        let ay = Double(aim.y)
        var sumW = 0.0, sumX = 0.0, sumY = 0.0
        for y in y0..<y1 {
            let row = y * s
            let gy = (Double(y) + 0.5) * invS
            let py = 0.5 + (gy - ay) * relZoom
            guard py >= 0.0 && py <= 1.0 else { continue }
            for x in x0..<x1 {
                let gx = (Double(x) + 0.5) * invS
                let px = 0.5 + (gx - ax) * relZoom
                guard px >= 0.0 && px <= 1.0 else { continue }
                let idx = row + x
                let wt = raster.edges[idx] + 0.35 * raster.foregroundDepth[idx]
                sumW += wt
                sumX += wt * px
                sumY += wt * py
            }
        }
        guard sumW > 1e-6 else { return 0.5 }
        let comX = sumX / sumW
        let comY = sumY / sumW
        return max(0.0, 1.0 - min(1.0, hypot(comX - 0.5, comY - 0.5) * 2.1))
    }

    private static func extractSharpForegroundClusters(raster: CompositionRaster) -> [SharpCluster] {
        let s = raster.side
        let n = s * s
        guard s >= 8, raster.foregroundDepth.count == n, raster.edges.count == n else { return [] }
        // Uniform-texture guard: flat ground/gravel/wall with no 3D CoreML depth relief and diffuse saliency has no isolated foreground subject
        if raster.hasCoreMLDepth {
            let sortedDepth = raster.foregroundDepth.sorted()
            let depthSpread = sortedDepth[Int(Double(n - 1) * 0.95)] - sortedDepth[Int(Double(n - 1) * 0.15)]
            if depthSpread < 0.14 && raster.subjectAttentionDominance < 0.34 {
                return []
            }
            if raster.structuralBlankSurface.count == n {
                let blankMean = raster.structuralBlankSurface.reduce(0.0, +) / Double(n)
                if blankMean > 0.65 && depthSpread < 0.18 {
                    return []
                }
            }
        }
        let sortedEdges = raster.edges.sorted()
        let e96 = max(1e-4, sortedEdges[Int(Double(n - 1) * 0.96)])
        let medianEdgeNorm = min(1.0, max(0.0, sortedEdges[n / 2] / e96))
        var edgeNorm = [Double](repeating: 0.0, count: n)
        for i in 0..<n {
            edgeNorm[i] = min(1.0, max(0.0, raster.edges[i] / e96))
        }
        var edgeSmooth = [Double](repeating: 0.0, count: n)
        for y in 0..<s {
            for x in 0..<s {
                var acc = 0.0
                var cnt = 0.0
                for dy in -1...1 {
                    let ny = y + dy
                    guard ny >= 0, ny < s else { continue }
                    let r = ny * s
                    for dx in -1...1 {
                        let nx = x + dx
                        guard nx >= 0, nx < s else { continue }
                        acc += edgeNorm[r + nx]
                        cnt += 1.0
                    }
                }
                edgeSmooth[y * s + x] = cnt > 0 ? acc / cnt : 0.0
            }
        }
        let hasChroma = raster.structuralChromaticAccentMap.count == n
        let hasSync = raster.synchronizedSaliency.count == n
        let meanLuma = raster.luminance.count == n
            ? raster.luminance.reduce(0.0, +) / Double(n)
            : 0.5

        var distinctMap = [Double](repeating: 0.0, count: n)
        var sharpDepth = [Double](repeating: 0.0, count: n)
        for i in 0..<n {
            let chroma = hasChroma ? min(1.0, max(0.0, raster.structuralChromaticAccentMap[i])) : 0.0
            let sync = hasSync ? min(1.0, max(0.0, raster.synchronizedSaliency[i])) : 0.0
            let lumaPop = raster.luminance.count == n ? min(1.0, abs(raster.luminance[i] - meanLuma) * 2.2) : 0.0
            let distinct = max(chroma, max(sync * 0.92, lumaPop * 0.62))
            distinctMap[i] = distinct
            let detailGate = 0.22 + 0.78 * max(edgeSmooth[i], distinct * 0.90)
            sharpDepth[i] = 0.40 * raster.foregroundDepth[i] * detailGate + 0.30 * edgeSmooth[i] + 0.30 * distinct
        }

        let sortedSD = sharpDepth.sorted()
        let p20 = sortedSD[Int(Double(n - 1) * 0.20)]
        let p82 = sortedSD[Int(Double(n - 1) * 0.82)]
        let p95 = sortedSD[Int(Double(n - 1) * 0.95)]
        guard p95 - p20 >= 0.14 else { return [] }
        let seedThresh = max(0.46, p82 + 0.28 * (p95 - p82))
        let growThresh = min(seedThresh - 0.04, max(0.28, p82 - 0.12 * (p95 - p82)))
        let maxClusterPixels = Int(Double(n) * 0.66)

        var visited = [Bool](repeating: false, count: n)
        var clusters: [SharpCluster] = []
        let dirs = [(-1, 0), (1, 0), (0, -1), (0, 1)]
        for sy in 0..<s {
            for sx in 0..<s {
                let start = sy * s + sx
                if visited[start] || sharpDepth[start] < seedThresh { continue }
                visited[start] = true
                var queue = [start]
                var head = 0
                var minX = sx, maxX = sx, minY = sy, maxY = sy
                var sumX = 0.0, sumY = 0.0, sumD = 0.0, sumS = 0.0, sumC = 0.0, pix = 0
                while head < queue.count {
                    let cur = queue[head]
                    head += 1
                    let cx = cur % s
                    let cy = cur / s
                    minX = min(minX, cx); maxX = max(maxX, cx)
                    minY = min(minY, cy); maxY = max(maxY, cy)
                    sumX += (Double(cx) + 0.5) / Double(s)
                    sumY += (Double(cy) + 0.5) / Double(s)
                    sumD += raster.foregroundDepth[cur]
                    sumS += edgeNorm[cur]
                    sumC += distinctMap[cur]
                    pix += 1
                    if pix >= maxClusterPixels { break }
                    for (dx, dy) in dirs {
                        let nx = cx + dx, ny = cy + dy
                        if nx >= 0, nx < s, ny >= 0, ny < s {
                            let ni = ny * s + nx
                            if !visited[ni] && sharpDepth[ni] >= growThresh {
                                visited[ni] = true
                                queue.append(ni)
                            }
                        }
                    }
                }
                let area = Double(pix) / Double(n)
                guard area >= 0.004 && area <= 0.68 else { continue }
                let x0 = Double(minX) / Double(s)
                let y0 = Double(minY) / Double(s)
                let x1 = Double(maxX + 1) / Double(s)
                let y1 = Double(maxY + 1) / Double(s)
                let cx = sumX / Double(pix)
                let cy = sumY / Double(pix)
                let box = CGRect(x: x0, y: y0, width: max(0.02, x1 - x0), height: max(0.02, y1 - y0))
                if isBottomStrip(box, center: CGPoint(x: cx, y: cy)) || isSideWall(box) { continue }
                let meanD = sumD / Double(pix)
                let meanS = sumS / Double(pix)
                let meanC = sumC / Double(pix)
                if area < 0.012 && (meanS < 0.22 || meanC < 0.40) { continue }
                if meanS < 0.10 && meanC < 0.26 { continue }
                // Same-row 3D depth pop guard: cancels ground/wall tilt gradients so flat gravel/pavement patches
                // without genuine 3D relief or strong chromatic accent never hallucinate a foreground subject
                if raster.hasCoreMLDepth {
                    var rowBgSum = 0.0
                    var rowBgCnt = 0
                    for ry in minY...maxY {
                        let rOff = ry * s
                        for rx in 0..<s {
                            if rx >= minX && rx <= maxX { continue }
                            rowBgSum += raster.foregroundDepth[rOff + rx]
                            rowBgCnt += 1
                        }
                    }
                    if rowBgCnt >= 8 {
                        let rowBgDepth = rowBgSum / Double(rowBgCnt)
                        let depthPop = meanD - rowBgDepth
                        if depthPop < 0.055 && meanC < 0.50 { continue }
                        // Uniform noisy textures (gravel/soil/brick) have high edges EVERYWHERE and ~0 same-row depth pop
                        if depthPop < 0.08 && meanS < 1.42 * max(0.05, medianEdgeNorm) { continue }
                    }
                }
                let dAim = hypot(cx - 0.50, cy - 0.46)
                let aimW = 0.68 + 0.55 * exp(-(dAim * dAim) / (2.0 * 0.26 * 0.26))
                let sc = (0.34 * meanD + 0.33 * meanS + 0.33 * meanC) * sqrt(max(0.012, area)) * aimW
                clusters.append(SharpCluster(
                    bounds: box, center: CGPoint(x: cx, y: cy),
                    meanDepth: meanD, meanSharpness: meanS, meanContrast: meanC, area: area, score: sc
                ))
            }
        }
        return clusters.sorted { $0.score > $1.score }
    }

    private struct HorizonRichness {
        let horizonY: Double?
        let skyRich: Double
        let groundRich: Double
    }

    private static func estimateHorizonAndRichness(
        detections: [DirectorDetection],
        raster: CompositionRaster,
        sceneHints: CompositionSceneHints,
        affinities: [String: Double]
    ) -> HorizonRichness {
        var hy: Double? = nil
        let skyBoxes = detections.filter { skyTokens.contains($0.label.lowercased()) && $0.confidence >= 0.13 }
        if let bestSky = skyBoxes.max(by: { Double($0.boundingBox.width) * $0.confidence < Double($1.boundingBox.width) * $1.confidence }),
           bestSky.boundingBox.minY < 0.16,
           (0.16...0.85).contains(bestSky.boundingBox.maxY) {
            hy = Double(bestSky.boundingBox.maxY)
        }
        if hy == nil {
            let groundBoxes = detections.filter { groundTokens.contains($0.label.lowercased()) && $0.confidence >= 0.15 }
            if let bestG = groundBoxes.max(by: { Double($0.boundingBox.width) * $0.confidence < Double($1.boundingBox.width) * $1.confidence }),
               (0.16...0.82).contains(bestG.boundingBox.minY),
               bestG.boundingBox.maxY > 0.68 {
                hy = Double(bestG.boundingBox.minY)
            }
        }
        if hy == nil, let mh = raster.measuredHorizon, mh.confidence >= 0.35, (0.16...0.82).contains(mh.y) {
            hy = Double(mh.y)
        }
        if hy == nil, let sh = sceneHints.estimatedHorizonY ?? raster.structuralEstimatedHorizonY, (0.16...0.82).contains(sh) {
            hy = sh
        }
        if hy == nil, raster.side >= 12, raster.foregroundDepth.count == raster.side * raster.side {
            let s = raster.side
            var rowMean = [Double](repeating: 0.0, count: s)
            for y in 0..<s {
                var sum = 0.0
                for x in 0..<s { sum += raster.foregroundDepth[y * s + x] }
                rowMean[y] = sum / Double(s)
            }
            let topMean = rowMean.prefix(s / 3).reduce(0.0, +) / Double(max(1, s / 3))
            let botMean = rowMean.suffix(s / 3).reduce(0.0, +) / Double(max(1, s / 3))
            if topMean < botMean - 0.14 {
                let yLo = Int(Double(s) * 0.18)
                let yHi = Int(Double(s) * 0.78)
                var bestGrad = -Double.infinity
                var bestRow = s / 2
                for y in yLo..<max(yLo + 1, min(s - 1, yHi)) {
                    let g = rowMean[y + 1] - rowMean[y]
                    if g > bestGrad { bestGrad = g; bestRow = y }
                }
                hy = Double(bestRow) / Double(s)
            }
        }

        guard let resolvedHy = hy else {
            return HorizonRichness(horizonY: nil, skyRich: 0.5, groundRich: 0.5)
        }
        let s = raster.side
        guard s >= 8, raster.luminance.count == s * s, raster.edges.count == s * s else {
            return HorizonRichness(horizonY: resolvedHy, skyRich: 0.55, groundRich: 0.45)
        }
        let cut = max(2, min(s - 2, Int(resolvedHy * Double(s))))
        let skyStats = bandRichness(yRange: 0..<cut, raster: raster)
        let groundStats = bandRichness(yRange: cut..<s, raster: raster)

        let skyCueBoost = max(
            affinities["dramatic_clouds"] ?? 0.0,
            max(affinities["sunset"] ?? 0.0, max(affinities["golden_hour"] ?? 0.0, affinities["horizon_sky"] ?? 0.0))
        )
        let skyRich = min(1.0, skyStats + max(0.0, skyCueBoost * 1.4))
        let groundRich = min(1.0, groundStats)
        return HorizonRichness(horizonY: resolvedHy, skyRich: skyRich, groundRich: groundRich)
    }

    private static func bandRichness(yRange: Range<Int>, raster: CompositionRaster) -> Double {
        let s = raster.side
        let count = max(1, yRange.count * s)
        var sumL = 0.0, sqL = 0.0, sumE = 0.0, sumAccent = 0.0
        let hasAccent = raster.structuralChromaticAccentMap.count == s * s
        for y in yRange {
            let row = y * s
            for x in 0..<s {
                let idx = row + x
                let l = raster.luminance[idx]
                sumL += l
                sqL += l * l
                sumE += raster.edges[idx]
                if hasAccent { sumAccent += raster.structuralChromaticAccentMap[idx] }
            }
        }
        let meanL = sumL / Double(count)
        let stdL = sqrt(max(0.0, sqL / Double(count) - meanL * meanL))
        let meanE = sumE / Double(count)
        let meanAccent = hasAccent ? sumAccent / Double(count) : 0.0
        return min(1.0, 1.8 * stdL + 2.0 * meanE + 1.2 * meanAccent)
    }

    private static func brightSkyAccentX(
        horizonY: Double,
        raster: CompositionRaster,
        detections: [DirectorDetection] = []
    ) -> Double? {
        if let sunOrMoon = detections.first(where: {
            let l = $0.label.lowercased()
            return (l == "sun" || l == "moon" || l == "mặt trời" || l == "mặt trăng") &&
                $0.confidence >= 0.22 && Double($0.boundingBox.midY) <= horizonY + 0.08
        }) {
            let sx = Double(sunOrMoon.boundingBox.midX)
            if (0.08...0.92).contains(sx) { return sx }
        }
        let s = raster.side
        guard s >= 8, raster.luminance.count == s * s else { return nil }
        let cut = max(2, min(s - 2, Int(horizonY * Double(s))))
        var skyVals: [Double] = []
        skyVals.reserveCapacity(cut * s)
        var peakVal = 0.0
        var peakX = s / 2
        for y in 0..<cut {
            let row = y * s
            for x in 0..<s {
                let v = raster.luminance[row + x]
                skyVals.append(v)
                if v > peakVal { peakVal = v; peakX = x }
            }
        }
        guard peakVal >= 0.93, skyVals.count >= 8 else { return nil }
        let sortedSky = skyVals.sorted()
        let p85 = sortedSky[Int(Double(sortedSky.count - 1) * 0.85)]
        guard peakVal - p85 >= 0.12 else { return nil }
        let normX = (Double(peakX) + 0.5) / Double(s)
        guard (0.08...0.92).contains(normX) else { return nil }
        return normX
    }

    private static func topSiglipScene(_ affinities: [String: Double]) -> String {
        guard !affinities.isEmpty else { return "general" }
        let groups: [(String, [String])] = [
            ("flower", ["flower", "flower_closeup", "macro"]),
            ("foliage", ["foliage", "foliage_garden", "forest_woods"]),
            ("sunset", ["sunset", "golden_hour"]),
            ("sky_clouds", ["sky", "horizon_sky", "dramatic_clouds", "clear_blue_sky"]),
            ("landscape", ["landscape", "mountain_vista", "ocean_beach", "water", "water_reflection"]),
            ("person_scenery", ["person_scenery", "portrait_fullbody"]),
            ("person", ["person", "portrait_closeup"]),
            ("group", ["group"]),
            ("animal", ["animal", "pet_portrait"]),
            ("architecture", ["building", "architecture_facade", "architecture_symmetry"]),
            ("street", ["street", "street_perspective", "night_city"]),
            ("food", ["food", "food_spread", "coffee_drink"]),
            ("indoor_room", ["indoor_furnished", "indoor_living_room"]),
            ("aperture", ["frame_aperture"]),
            ("object", ["object", "single_product", "tabletop_ensemble", "desk_workspace"]),
        ]
        var bestName = "general"
        var bestVal = -Double.infinity
        for (name, keys) in groups {
            let v = keys.compactMap { affinities[$0] }.max() ?? -Double.infinity
            if v > bestVal {
                bestVal = v
                bestName = name
            }
        }
        return bestVal > 0.01 ? bestName : "general"
    }

    private struct NeuralProposalSummary {
        struct Entry {
            let box: CGRect
            let relZoom: Double
            let score: Double
        }

        let bestBox: CGRect
        let attentionCenter: CGPoint
        let attentionBox: CGRect
        let baseScore: Double
        let minScore: Double
        let maxScore: Double
        let hasLearnedScores: Bool
        let entries: [Entry]

        func peakBox(nearRelativeZoom target: Double) -> CGRect? {
            let targetSpan = min(1.0, 1.0 / max(0.35, target))
            let matches = entries.filter { abs(Double($0.box.width) - targetSpan) < 0.16 || abs($0.relZoom - target) < 0.24 }
            return matches.max(by: { $0.score < $1.score })?.box
        }

        func interpolatedScore(for crop: CGRect) -> Double {
            guard !entries.isEmpty else { return 0.5 }
            var nearest: [(dist: Double, score: Double)] = []
            nearest.reserveCapacity(9)
            for e in entries {
                let d = abs(Double(e.box.minX - crop.minX)) +
                    abs(Double(e.box.minY - crop.minY)) +
                    abs(Double(e.box.maxX - crop.maxX)) +
                    abs(Double(e.box.maxY - crop.maxY))
                if nearest.count < 8 {
                    nearest.append((d, e.score))
                    if nearest.count == 8 { nearest.sort { $0.dist < $1.dist } }
                } else if d < nearest[7].dist {
                    nearest[7] = (d, e.score)
                    nearest.sort { $0.dist < $1.dist }
                }
            }
            var wSum = 0.0
            var valSum = 0.0
            for item in nearest {
                let w = exp(-item.dist * 18.0)
                wSum += w
                valSum += w * item.score
            }
            return wSum > 1e-9 ? (valSum / wSum) : (nearest.first?.score ?? baseScore)
        }

        func panProxyScore(around aim: CGPoint) -> Double {
            let s: CGFloat = 0.86
            let vx0 = max(0.0, min(1.0 - s, aim.x - s * 0.5))
            let vy0 = max(0.0, min(1.0 - s, aim.y - s * 0.5))
            return interpolatedScore(for: CGRect(x: vx0, y: vy0, width: s, height: s))
        }
    }

    private static func summarizeNeuralProposals(_ proposals: [CompositionProposal], fallbackBaseZoom: Double) -> NeuralProposalSummary {
        guard !proposals.isEmpty else {
            let fallbackBox = CGRect(x: 0.15, y: 0.15, width: 0.70, height: 0.70)
            return NeuralProposalSummary(
                bestBox: fallbackBox,
                attentionCenter: CGPoint(x: 0.50, y: 0.50),
                attentionBox: fallbackBox,
                baseScore: 0.5, minScore: 0.5, maxScore: 0.5, hasLearnedScores: false, entries: []
            )
        }
        let baseZoom = max(0.5, Double(proposals.first(where: \.isUnchangedView)?.zoom ?? proposals.first?.zoom ?? CGFloat(fallbackBaseZoom)))
        let gaicValues = proposals.map(\.gaicScore)
        let hasGAICVariance = (gaicValues.max() ?? 0.5) - (gaicValues.min() ?? 0.5) > 0.005

        func effectiveScore(_ p: CompositionProposal) -> Double {
            if hasGAICVariance {
                let clampedScore = min(1.0, max(0.0, p.score))
                return 0.72 * p.gaicScore + 0.28 * clampedScore
            }
            return min(1.0, max(0.0, p.score))
        }

        var entries: [NeuralProposalSummary.Entry] = []
        entries.reserveCapacity(proposals.count)
        var bestBox = CGRect(x: 0.15, y: 0.15, width: 0.70, height: 0.70)
        var bestScore = -Double.infinity
        var minScore = Double.infinity
        var maxScore = -Double.infinity
        var baseScore = 0.5

        for p in proposals {
            let minX = max(0.0, min(1.0, Double(p.sourceCorners.map(\.x).min() ?? 0.0)))
            let maxX = max(0.0, min(1.0, Double(p.sourceCorners.map(\.x).max() ?? 1.0)))
            let minY = max(0.0, min(1.0, Double(p.sourceCorners.map(\.y).min() ?? 0.0)))
            let maxY = max(0.0, min(1.0, Double(p.sourceCorners.map(\.y).max() ?? 1.0)))
            let box = CGRect(x: minX, y: minY, width: max(0.05, maxX - minX), height: max(0.05, maxY - minY))
            let sc = effectiveScore(p)
            let relZ = max(0.35, Double(p.zoom) / baseZoom)
            entries.append(NeuralProposalSummary.Entry(box: box, relZoom: relZ, score: sc))
            if p.isUnchangedView { baseScore = sc }
            if sc < minScore { minScore = sc }
            if sc > maxScore { maxScore = sc }
            if sc > bestScore {
                bestScore = sc
                bestBox = box
            }
        }
        if !minScore.isFinite { minScore = 0.5 }
        if !maxScore.isFinite { maxScore = 0.5 }
        let hasLearned = hasGAICVariance || (maxScore - minScore > 0.015)

        let tightEntries = entries.filter { Double($0.box.width) <= 0.78 }.sorted { $0.score > $1.score }
        var attCenter = CGPoint(x: bestBox.midX, y: bestBox.midY)
        var attBox = bestBox
        if let lead = tightEntries.first {
            let topK = Array(tightEntries.prefix(10))
            var wSum = 0.0, cxSum = 0.0, cySum = 0.0
            for e in topK {
                let w = exp((e.score - lead.score) * 18.0)
                wSum += w
                cxSum += w * Double(e.box.midX)
                cySum += w * Double(e.box.midY)
            }
            if wSum > 1e-6 {
                attCenter = CGPoint(x: cxSum / wSum, y: cySum / wSum)
            }
            let top5 = Array(tightEntries.prefix(5))
            var w5Sum = 0.0, ax0 = 0.0, ay0 = 0.0, ax1 = 0.0, ay1 = 0.0
            for e in top5 {
                let w = exp((e.score - lead.score) * 18.0)
                w5Sum += w
                ax0 += w * Double(e.box.minX)
                ay0 += w * Double(e.box.minY)
                ax1 += w * Double(e.box.maxX)
                ay1 += w * Double(e.box.maxY)
            }
            if w5Sum > 1e-6 {
                let rx0 = ax0 / w5Sum
                let ry0 = ay0 / w5Sum
                let rw = max(0.08, (ax1 / w5Sum) - rx0)
                let rh = max(0.08, (ay1 / w5Sum) - ry0)
                attBox = CGRect(x: rx0, y: ry0, width: rw, height: rh)
            }
        }
        return NeuralProposalSummary(
            bestBox: bestBox, attentionCenter: attCenter, attentionBox: attBox,
            baseScore: baseScore, minScore: minScore, maxScore: maxScore,
            hasLearnedScores: hasLearned, entries: entries
        )
    }

    private static func buildExplanation(
        role: DirectorPhotographicRole,
        localizedLabel: String,
        destG: CGPoint,
        zoom: CGFloat,
        currentZoom: CGFloat,
        style: DirectorCompositionStyle,
        horizonY: Double?,
        zoomState: DirectorZoomState,
        requiresPanBeforeZoom: Bool,
        idealZoomAfterPan: CGFloat
    ) -> String {
        let side = destG.x < 0.45 ? "trái" : (destG.x > 0.55 ? "phải" : "giữa")
        let subjectName = localizedLabel.lowercased()

        if requiresPanBeforeZoom {
            if zoom > currentZoom + 0.12 {
                return String(
                    format: "Chủ thể lệch tâm — tạm zoom %.1fx giữ trọn %@, dịch máy rồi mới zoom %.1fx",
                    zoom, subjectName, idealZoomAfterPan
                )
            } else {
                return String(
                    format: "Chủ thể sát mép — giữ %.1fx không cắt viền, dịch máy rồi mới zoom %.1fx",
                    zoom, idealZoomAfterPan
                )
            }
        }

        if zoomState == .zoomOut && zoom >= currentZoom - 0.08 {
            return "Chủ thể quá sát/bị cắt viền — hãy lùi máy ra xa một bước để lấy trọn \(subjectName)"
        }

        let zoomTag: String
        if zoom < currentZoom - 0.10 {
            zoomTag = String(format: " · Zoom out %.1fx", zoom)
        } else if zoom > currentZoom + 0.10 {
            zoomTag = String(format: " · Zoom quang học %.1fx", zoom)
        } else {
            zoomTag = ""
        }

        switch style {
        case .keepNatural:
            return "Khung hình \(subjectName) đã cân đối tự nhiên, giữ nguyên bố cục đẹp\(zoomTag)"
        case .ultraWide:
            return String(format: "Chủ thể quá lớn/bị cắt — mở rộng góc %.1fx để giữ trọn %@", zoom, subjectName)
        case .lowHorizonSky:
            let hSuffix = horizonY != nil ? "" : " ước lượng"
            return "Hạ đường chân trời\(hSuffix) xuống 1/3 dưới để tôn mây trời\(zoomTag)"
        case .highHorizonGround:
            let hSuffix = horizonY != nil ? "" : " ước lượng"
            return "Đưa đường chân trời\(hSuffix) lên 1/3 trên để tôn tiền cảnh\(zoomTag)"
        case .mirrorHorizon:
            return "Căn đường chân trời giữa khung tôn hiệu ứng phản chiếu đối xứng\(zoomTag)"
        case .centerFocus, .symmetry:
            return "Đặt \(subjectName) tập trung giữa khung theo bố cục cân đối\(zoomTag)"
        case .elevatedCenter:
            return "Đặt \(subjectName) giữa trục với khoảng nền thoáng bên dưới\(zoomTag)"
        case .groundedCenter:
            return "Đặt \(subjectName) vững trọng tâm với khoảng thở thoáng phía trên\(zoomTag)"
        case .openHeadroom:
            return "Mở khoảng không thoáng phía trên để tôn nổi bật \(subjectName)\(zoomTag)"
        case .negativeSpace:
            return "Tạo không gian âm tối giản quanh \(subjectName) (lệch \(side))\(zoomTag)"
        case .diagonalDynamic:
            return "Đặt \(subjectName) theo đường chéo năng động (\(side)) tạo chiều sâu\(zoomTag)"
        case .lookingRoom:
            return "Đưa \(subjectName) về phía \(side), mở khoảng thở tự nhiên theo hướng nhìn\(zoomTag)"
        case .leadingLines:
            return "Căn đường dẫn phối cảnh hút mắt về \(subjectName)\(zoomTag)"
        case .frameInFrame:
            return "Căn trọn khung nhìn tự nhiên theo bố cục khung trong khung\(zoomTag)"
        case .subtleBalance:
            return "Cân bằng \(subjectName) lệch nhẹ về \(side) gọn gàng, tránh rối viền\(zoomTag)"
        case .ruleOfThirds:
            return "Đặt \(subjectName) tại điểm nhấn \(side) theo bố cục 1/3\(zoomTag)"
        case .goldenRatio:
            return "Đặt \(subjectName) theo trục tỉ lệ vàng (\(side))\(zoomTag)"
        case .goldenSpiral:
            return "Dẫn ánh nhìn xoắn ốc Fibonacci về \(subjectName) (\(side))\(zoomTag)"
        case .neuralFreeform:
            return "AI tối ưu tự do vị trí \(subjectName) theo thẩm mỹ & độ thoáng nền\(zoomTag)"
        }
    }
}
