import SwiftUI

// MARK: - Unified Native Apple SF Symbols Iconography for Photo Darkroom & Toolbar
// Replaces hand-drawn Canvas paths with optically hinted iOS 17+ SF Symbols for razor-sharp
// Retina legibility, consistent optical stroke weight, and zero "AI-drawn" visual artifacts.

public enum StudioOpticalIcon: String, CaseIterable, Identifiable, Sendable {
    // 1. Header & Primary Actions
    case close
    case info
    case save
    case share
    case more
    case undo
    case redo
    case splitCompare
    case liveText
    case reset

    // 2. Main Navigation & Catalog
    case tabLook
    case tabAdjust
    case tabEffects
    case tabAIEdit
    case tabCrop
    case catalogGrid
    case favoriteHeart

    // 3. 16 Adjustment Tools
    case brilliance
    case exposure
    case brightness
    case blackPoint
    case whites
    case contrast
    case highlights
    case shadows
    case warmth
    case tint
    case saturation
    case vibrance
    case hsl
    case curves
    case detail
    case noiseReduction

    // 4. 14 Optical & Analog Effects
    case grain
    case halation
    case bloom
    case vignette
    case dust
    case flare
    case leak
    case burn
    case expired
    case fade
    case prism
    case star
    case date
    case frame

    // 5. Crop Sub-Tools, AI Auto & Confirm
    case aspectRatio
    case straighten
    case rotate90
    case flipHorizontal
    case aiBalance
    case confirmCheck

    // Auxiliary Micro-Icons
    case backChevron
    case shuffle
    case plusNew

    public var id: String { rawValue }

    public var sfSymbolName: String {
        switch self {
        // 1. Header & Primary Actions
        case .close:            return "xmark"
        case .info:             return "info.circle"
        case .save:             return "square.and.arrow.down"
        case .share:            return "square.and.arrow.up"
        case .more:             return "ellipsis"
        case .undo:             return "arrow.uturn.backward"
        case .redo:             return "arrow.uturn.forward"
        case .splitCompare:     return "square.split.2x1"
        case .liveText:         return "text.viewfinder"
        case .reset:            return "arrow.counterclockwise"

        // 2. Main Navigation & Catalog
        case .tabLook:          return "camera.filters"
        case .tabAdjust:        return "slider.horizontal.3"
        case .tabEffects:       return "camera.aperture"
        case .tabAIEdit:        return "paintbrush.pointed"
        case .tabCrop:          return "crop.rotate"
        case .catalogGrid:      return "square.grid.2x2"
        case .favoriteHeart:    return "heart"

        // 3. 16 Adjustment Tools
        case .brilliance:       return "rays"
        case .exposure:         return "plusminus.circle"
        case .brightness:       return "sun.max"
        case .blackPoint:       return "circle.inset.filled"
        case .whites:           return "smallcircle.filled.circle"
        case .contrast:         return "circle.lefthalf.filled"
        case .highlights:       return "circle.tophalf.filled"
        case .shadows:          return "circle.bottomhalf.filled"
        case .warmth:           return "thermometer.medium"
        case .tint:             return "eyedropper"
        case .saturation:       return "drop.halffull"
        case .vibrance:         return "diamond"
        case .hsl:              return "circle.hexagongrid"
        case .curves:           return "point.topleft.down.curvedto.point.bottomright.up"
        case .detail:           return "triangle.lefthalf.filled"
        case .noiseReduction:   return "aqi.low"

        // 4. 14 Optical & Analog Effects
        case .grain:            return "aqi.medium"
        case .halation:         return "circle.circle"
        case .bloom:            return "sun.haze"
        case .vignette:         return "viewfinder.circle"
        case .dust:             return "aqi.high"
        case .flare:            return "light.max"
        case .leak:             return "sun.horizon"
        case .burn:             return "flame"
        case .expired:          return "hourglass"
        case .fade:             return "circle.dashed"
        case .prism:            return "pyramid"
        case .star:             return "sparkle"
        case .date:             return "calendar"
        case .frame:            return "photo.artframe"

        // 5. Crop Sub-Tools, AI Auto & Confirm
        case .aspectRatio:      return "aspectratio"
        case .straighten:       return "level"
        case .rotate90:         return "rotate.right"
        case .flipHorizontal:   return "arrow.left.and.right.righttriangle.left.righttriangle.right"
        case .aiBalance:        return "wand.and.stars"
        case .confirmCheck:     return "checkmark"

        // Auxiliary
        case .backChevron:      return "chevron.left"
        case .shuffle:          return "shuffle"
        case .plusNew:          return "plus"
        }
    }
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
        Image(systemName: icon.sfSymbolName)
            .font(.system(size: max(10, size * 0.86), weight: strokeScale > 1.08 ? .semibold : .regular))
            .symbolRenderingMode(.monochrome)
            .foregroundColor(color)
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
