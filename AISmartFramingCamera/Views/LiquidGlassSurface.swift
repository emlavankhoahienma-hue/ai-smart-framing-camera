//
//  LiquidGlassSurface.swift
//  AISmartFramingCamera
//
//  Unified Apple-Calibrated Liquid Glass Surface, Zero-CAMetalLayer IOSurface Batcher & 120 FPS Sliding Lens (v3 Rebuild):
//    - iOS 26+: 100% Native Apple Liquid Glass (`.glassEffect`, `GlassEffectContainer`, `.glassEffectID`, `.glassEffectUnion`).
//               Zero emulation code, zero C++/Metal overhead!
//    - iOS 17–18:
//      * ZERO `CAMetalLayer`s for glass surfaces!
//      * Dark-chrome base (over #000000): 120 FPS SwiftUI `[[stitchable]] liquidGlassDarkChromeSurface` `.colorEffect`
//        (0 IOSurface, 0 CADisplayLink, 0 VRAM, IMPOSSIBLE to disappear on exit/re-entry!).
//      * Live-camera/photo refraction (Tier A): Lazy double-buffered `IOSurface` (`CALayer.contents = ioSurface`) rendered via
//        ONE centralized `LiquidGlassDisplayClock` + ONE batched `MTLCommandBuffer` per vsync!
//        Atomically swaps `layer.contents` ONLY when `cmdBuf.status == .completed` -> ZERO blank frames, ZERO progressive loss!
//      * Reactive `LiquidGlassEnvironmentObserver`: atomic graceful degradation/recovery on thermal/LowPower/ReduceTransparency!
//      * 120 FPS Unified Sliding Crystal Lens (`LiquidGlassSlidingLensModifier`) with `.compositingGroup()` (ZERO tile overlap seam!).
//

import SwiftUI
import UIKit
import Metal
import QuartzCore
import IOSurface
import simd

// MARK: - Public Configuration Types

public enum LiquidGlassBackdropMode: Sendable, Equatable {
    case automatic      // Tier A live IOSurface refraction whenever intersecting camera/photo, 120fps SwiftUI dark crystal otherwise
    case liveBackdrop   // Prefer live camera/photo GPU refraction
    case systemMaterial // Native UIVisualEffectView blur + band-limited directional rim (best for scrolling sheets)
}

public enum LiquidGlassShapeKind: Sendable, Equatable {
    case capsule
    case circle
    case roundedRect(CGFloat)

    public func resolvedCornerRadius(for size: CGSize) -> CGFloat {
        let minHalf = min(size.width, size.height) * 0.5
        switch self {
        case .capsule, .circle:
            return minHalf
        case .roundedRect(let r):
            return min(r, minHalf)
        }
    }

    public var debugLabel: String {
        switch self {
        case .capsule: return "capsule"
        case .circle: return "circle"
        case .roundedRect(let r): return "rr(\(Int(r)))"
        }
    }
}

// MARK: - Reusable Tactile Apple Liquid Glass Button Styles

public struct LiquidGlassTactileButtonStyle: ButtonStyle {
    public let pressedScale: CGFloat

    public init(pressedScale: CGFloat = 0.92) {
        self.pressedScale = pressedScale
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1.0)
            .brightness(configuration.isPressed ? 0.04 : 0.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.68), value: configuration.isPressed)
    }
}

/// Clean native Apple Dark Studio orb button (non-Liquid Glass — 0 Metal, 0 IOSurface, neutral hairline).
public struct CleanStudioOrbButtonStyle: ButtonStyle {
    public let isHighlighted: Bool
    public let pressedScale: CGFloat

    public init(isHighlighted: Bool = false, pressedScale: CGFloat = 0.91) {
        self.isHighlighted = isHighlighted
        self.pressedScale = pressedScale
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                ZStack {
                    Circle()
                        .fill(isHighlighted ? Color.white.opacity(0.18) : Color(white: 0.13).opacity(0.92))
                    Circle()
                        .strokeBorder(
                            Color.white.opacity(isHighlighted ? 0.20 : 0.11),
                            lineWidth: 0.55
                        )
                }
            )
            .scaleEffect(configuration.isPressed ? pressedScale : 1.0)
            .brightness(configuration.isPressed ? 0.05 : 0.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.72), value: configuration.isPressed)
    }
}

/// Zero-gesture-conflict Liquid Glass `ButtonStyle` for floating camera buttons & orbs:
/// - iOS 26+: 100% native `.glassEffect(finalGlass.interactive(), in: shape)`
/// - iOS 17–18: drives BOTH the 120 FPS dark-chrome shader AND live IOSurface physics directly from `configuration.isPressed`.
public struct LiquidGlassOrbButtonStyle: ButtonStyle {
    public let role: LiquidGlassRole
    public let variant: LiquidGlassOpticalVariant
    public let tint: Color
    public let tintOpacity: Double
    public let shapeKind: LiquidGlassShapeKind
    public let backdropMode: LiquidGlassBackdropMode
    public let pressedScale: CGFloat

    public init(
        role: LiquidGlassRole = .floatingActionOrb,
        variant: LiquidGlassOpticalVariant? = nil,
        tint: Color = AlignTheme.studioGlassTint,
        tintOpacity: Double? = nil,
        in shapeKind: LiquidGlassShapeKind = .circle,
        backdrop: LiquidGlassBackdropMode = .automatic,
        pressedScale: CGFloat = 0.92
    ) {
        let spec = LiquidGlassSpec.spec(for: role)
        self.role = role
        self.variant = variant ?? spec.variant
        self.tint = tint
        self.tintOpacity = tintOpacity ?? spec.liveTintOpacity
        self.shapeKind = shapeKind
        self.backdropMode = backdrop
        self.pressedScale = pressedScale
    }

    public func makeBody(configuration: Configuration) -> some View {
        LiquidGlassOrbButtonBody(
            configuration: configuration,
            role: role,
            variant: variant,
            tint: tint,
            tintOpacity: tintOpacity,
            shapeKind: shapeKind,
            backdropMode: backdropMode,
            pressedScale: pressedScale
        )
    }
}

private struct LiquidGlassOrbButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let role: LiquidGlassRole
    let variant: LiquidGlassOpticalVariant
    let tint: Color
    let tintOpacity: Double
    let shapeKind: LiquidGlassShapeKind
    let backdropMode: LiquidGlassBackdropMode
    let pressedScale: CGFloat

    @State private var rippleID: Int = 0
    @State private var measuredCenter: CGPoint = CGPoint(x: 22, y: 22)

    @ViewBuilder
    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let baseGlass: Glass = (variant == .regular) ? .regular : .clear
            let calibratedAlpha = (variant == .regular) ? min(0.46, tintOpacity * 0.72) : min(0.24, tintOpacity * 0.55)
            let tinted: Glass = calibratedAlpha > 0.01 ? baseGlass.tint(tint.opacity(calibratedAlpha)) : baseGlass
            let finalGlass: Glass = tinted.interactive()
            Group {
                switch shapeKind {
                case .capsule:
                    configuration.label.glassEffect(finalGlass, in: Capsule())
                case .circle:
                    configuration.label.glassEffect(finalGlass, in: Circle())
                case .roundedRect(let r):
                    configuration.label.glassEffect(finalGlass, in: RoundedRectangle(cornerRadius: r, style: .continuous))
                }
            }
        } else {
            ios17OrbBody
        }
        #else
        ios17OrbBody
        #endif
    }

    private var ios17OrbBody: some View {
        configuration.label
            .background(
                GeometryReader { geo in
                    LiquidGlassBackgroundSurface(
                        role: role,
                        variant: variant,
                        tint: tint,
                        tintOpacity: tintOpacity,
                        borderOpacity: 0.0,
                        shapeKind: shapeKind,
                        interactive: false,
                        backdropMode: backdropMode,
                        isPressed: configuration.isPressed,
                        dragNormalized: .zero,
                        rippleRequestID: rippleID,
                        rippleOrigin: measuredCenter
                    )
                    .onAppear {
                        measuredCenter = CGPoint(x: geo.size.width * 0.5, y: geo.size.height * 0.5)
                    }
                    .onChangeCompatible(of: geo.size) { newSize in
                        measuredCenter = CGPoint(x: newSize.width * 0.5, y: newSize.height * 0.5)
                    }
                }
            )
            .scaleEffect(configuration.isPressed ? pressedScale : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.68), value: configuration.isPressed)
            .onChangeCompatible(of: configuration.isPressed) { pressed in
                if pressed {
                    rippleID &+= 1
                }
            }
    }
}

// MARK: - 120 FPS Pure-SwiftUI Dark-Chrome Studio Crystal Backing (0 CAMetalLayer, 0 IOSurface, 0 CADisplayLink!)

private struct LiquidGlassDarkChromeLayer: View {
    let shapeKind: LiquidGlassShapeKind
    let isPressed: Bool
    let isActiveBoost: Bool
    let elevation: Float

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let r = shapeKind.resolvedCornerRadius(for: size)
            if size.width > 2 && size.height > 2 {
                // Non-clear backing guarantees SwiftUI never optimizes away `.colorEffect`!
                Rectangle()
                    .fill(Color.white)
                    .frame(width: size.width, height: size.height)
                    .colorEffect(
                        ShaderLibrary.liquidGlassDarkChromeSurface(
                            .float2(Float(size.width), Float(size.height)),
                            .float(Float(r)),
                            .float(isPressed ? 1.0 : 0.0),
                            .float(isActiveBoost ? 1.0 : 0.0),
                            .float2(-0.46, -0.78),
                            .float(Float(max(1.0, displayScale))),
                            .float(elevation)
                        )
                    )
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - 120 FPS Unified Two-Body Liquid Glass Panel + Sliding Droplet Modifier (`ẢNH | PRO | VIDEO`)

public struct LiquidGlassSlidingLensModifier: ViewModifier, Animatable {
    public var lensCenterX: CGFloat
    public var lensCenterY: CGFloat
    public var lensHalfWidth: CGFloat
    public var lensHalfHeight: CGFloat
    public var activeLift: CGFloat
    public var viewSize: CGSize
    public var panelHalfSize: CGSize
    public var lightDirXY: CGPoint
    public var isVideoBackdrop: Bool
    public var isLiveZoomStyle: Bool
    public var isEnabled: Bool

    @Environment(\.displayScale) private var displayScale

    public var animatableData: AnimatablePair<
        AnimatablePair<CGFloat, CGFloat>,
        AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat>
    > {
        get {
            AnimatablePair(
                AnimatablePair(lensCenterX, activeLift),
                AnimatablePair(AnimatablePair(lensHalfWidth, lensHalfHeight), lightDirXY.x)
            )
        }
        set {
            lensCenterX = newValue.first.first
            activeLift = newValue.first.second
            lensHalfWidth = newValue.second.first.first
            lensHalfHeight = newValue.second.first.second
            lightDirXY.x = newValue.second.second
        }
    }

    public init(
        lensCenterX: CGFloat,
        lensCenterY: CGFloat,
        lensHalfWidth: CGFloat,
        lensHalfHeight: CGFloat,
        activeLift: CGFloat,
        viewSize: CGSize,
        panelHalfSize: CGSize = CGSize(width: 98, height: 20),
        lightDirXY: CGPoint = CGPoint(x: -0.42, y: -0.82),
        isVideoBackdrop: Bool = false,
        isLiveZoomStyle: Bool = false,
        isEnabled: Bool = true
    ) {
        self.lensCenterX = lensCenterX
        self.lensCenterY = lensCenterY
        self.lensHalfWidth = lensHalfWidth
        self.lensHalfHeight = lensHalfHeight
        self.activeLift = activeLift
        self.viewSize = viewSize
        self.panelHalfSize = panelHalfSize
        self.lightDirXY = lightDirXY
        self.isVideoBackdrop = isVideoBackdrop
        self.isLiveZoomStyle = isLiveZoomStyle
        self.isEnabled = isEnabled
    }

    @ViewBuilder
    public func body(content: Content) -> some View {
        if isEnabled && viewSize.width > 8 && viewSize.height > 8 {
            // Full-bounds micro-alpha backing + `.compositingGroup()` guarantees ONE continuous padded layer
            // before `.layerEffect` runs -> BOTH the outer Liquid Glass panel AND inner sliding droplet render
            // cleanly in one 120 FPS pass with zero child-tile seams and zero border clipping!
            ZStack {
                Rectangle()
                    .fill(Color.white.opacity(0.0001))
                    .frame(width: viewSize.width, height: viewSize.height)
                content
            }
            .frame(width: viewSize.width, height: viewSize.height)
            .compositingGroup()
            .layerEffect(
                ShaderLibrary.liquidGlassTabDroplet(
                    .float2(Float(viewSize.width), Float(viewSize.height)),
                    .float2(Float(max(8, panelHalfSize.width)), Float(max(8, panelHalfSize.height))),
                    .float2(Float(lensCenterX), Float(lensCenterY)),
                    .float2(Float(max(4, lensHalfWidth)), Float(max(4, lensHalfHeight))),
                    .float(Float(max(0, min(1, activeLift)))),
                    .float2(Float(lightDirXY.x), Float(lightDirXY.y)),
                    .float(Float(max(1.0, displayScale))),
                    .float(isVideoBackdrop ? 1.0 : 0.0)
                ),
                maxSampleOffset: CGSize(width: 14, height: 14)
            )
        } else {
            content
        }
    }
}

// Keep legacy typealias so any external references stay source-compatible
public typealias LiquidGlassTabLensModifier = LiquidGlassSlidingLensModifier

// MARK: - Shared Metaball Container Environment & Preference Channel (iOS 17–18 Only)

private struct LiquidGlassChildShape: Equatable, Sendable {
    let id: String
    let rectInContainer: CGRect
    let cornerRadius: CGFloat
    let activeWeight: Float
}

private struct LiquidGlassMetaballPreferenceKey: PreferenceKey {
    static let defaultValue: [LiquidGlassChildShape] = []
    static func reduce(value: inout [LiquidGlassChildShape], nextValue: () -> [LiquidGlassChildShape]) {
        value.append(contentsOf: nextValue())
    }
}

private struct InsideLiquidGlassContainerKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

private struct LiquidGlassContainerSpaceKey: EnvironmentKey {
    static let defaultValue: String = "AlignLiquidGlassContainerSpace"
}

private extension EnvironmentValues {
    var isInsideLiquidGlassContainer: Bool {
        get { self[InsideLiquidGlassContainerKey.self] }
        set { self[InsideLiquidGlassContainerKey.self] = newValue }
    }

    var liquidGlassContainerSpaceName: String {
        get { self[LiquidGlassContainerSpaceKey.self] }
        set { self[LiquidGlassContainerSpaceKey.self] = newValue }
    }
}

// MARK: - Unified Liquid Glass Container (iOS 26 Native GlassEffectContainer / iOS 17–18 IOSurface Metaball)

public struct LiquidGlassContainer<Content: View>: View {
    public let spacing: CGFloat
    public let variant: LiquidGlassOpticalVariant
    public let tint: Color
    public let tintOpacity: Double
    public let backdropMode: LiquidGlassBackdropMode
    private let content: () -> Content

    @ObservedObject private var envObserver = LiquidGlassEnvironmentObserver.shared
    @State private var childShapes: [LiquidGlassChildShape] = []
    @State private var containerSpaceID: String = "LGContainer_\(UUID().uuidString)"

    public init(
        spacing: CGFloat = 14,
        variant: LiquidGlassOpticalVariant = .regular,
        tint: Color = AlignTheme.studioGlassTint,
        tintOpacity: Double = 0.24,
        backdropMode: LiquidGlassBackdropMode = .automatic,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.spacing = spacing
        self.variant = variant
        self.tint = tint
        self.tintOpacity = tintOpacity
        self.backdropMode = backdropMode
        self.content = content
    }

    @ViewBuilder
    public var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            ios17MetaballContainer
        }
        #else
        ios17MetaballContainer
        #endif
    }

    private var ios17MetaballContainer: some View {
        content()
            .environment(\.isInsideLiquidGlassContainer, true)
            .environment(\.liquidGlassContainerSpaceName, containerSpaceID)
            .coordinateSpace(name: containerSpaceID)
            .onPreferenceChange(LiquidGlassMetaballPreferenceKey.self) { next in
                if next != childShapes {
                    childShapes = next
                }
            }
            .background {
                if !childShapes.isEmpty && envObserver.isOpticalActive && LiquidGlassMetalEngine.shared.isReady {
                    let capsules: [NLGCapsuleDescC] = childShapes.prefix(8).map { item in
                        NLGCapsuleDescC(
                            centerX: Float(item.rectInContainer.midX),
                            centerY: Float(item.rectInContainer.midY),
                            halfW: Float(max(1, item.rectInContainer.width * 0.5)),
                            halfH: Float(max(1, item.rectInContainer.height * 0.5)),
                            cornerRadius: Float(item.cornerRadius),
                            activeWeight: item.activeWeight
                        )
                    }
                    LiquidGlassIOSurfaceRepresentable(
                        role: .floatingHudCapsule,
                        variant: variant,
                        tint: tint,
                        tintOpacity: tintOpacity,
                        borderOpacity: 0.0,
                        shapeKind: .capsule,
                        backdropMode: backdropMode,
                        explicitCapsules: capsules,
                        metaballSmoothK: Float(min(22.0, max(6.0, spacing * 0.92))),
                        isPressed: false,
                        dragNormalized: .zero,
                        rippleRequestID: 0,
                        rippleOrigin: .zero,
                        onLiveCoverageChanged: nil
                    )
                    .allowsHitTesting(false)
                }
            }
    }
}

// MARK: - Standalone Unified Liquid Glass Surface Background

public struct LiquidGlassBackgroundSurface: View {
    public let role: LiquidGlassRole
    public let variant: LiquidGlassOpticalVariant
    public let tint: Color
    public let tintOpacity: Double
    public let borderOpacity: Double
    public let shapeKind: LiquidGlassShapeKind
    public let interactive: Bool
    public let backdropMode: LiquidGlassBackdropMode
    public let isPressed: Bool
    public let dragNormalized: CGSize
    public let rippleRequestID: Int
    public let rippleOrigin: CGPoint

    @ObservedObject private var envObserver = LiquidGlassEnvironmentObserver.shared
    @Environment(\.isInsideLiquidGlassContainer) private var isInsideContainer
    @Environment(\.liquidGlassContainerSpaceName) private var containerSpaceName
    @State private var childID: String = UUID().uuidString
    @State private var isLiveIOSurfaceCovering: Bool = false

    public init(
        role: LiquidGlassRole = .floatingHudCapsule,
        variant: LiquidGlassOpticalVariant = .regular,
        tint: Color = AlignTheme.studioGlassTint,
        tintOpacity: Double = 0.24,
        borderOpacity: Double = 0.0,
        shapeKind: LiquidGlassShapeKind = .capsule,
        interactive: Bool = false,
        backdropMode: LiquidGlassBackdropMode = .automatic,
        isPressed: Bool = false,
        dragNormalized: CGSize = .zero,
        rippleRequestID: Int = 0,
        rippleOrigin: CGPoint = .zero
    ) {
        self.role = role
        self.variant = variant
        self.tint = tint
        self.tintOpacity = tintOpacity
        self.borderOpacity = borderOpacity
        self.shapeKind = shapeKind
        self.interactive = interactive
        self.backdropMode = backdropMode
        self.isPressed = isPressed
        self.dragNormalized = dragNormalized
        self.rippleRequestID = rippleRequestID
        self.rippleOrigin = rippleOrigin
    }

    @ViewBuilder
    public var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            nativeIOS26GlassShape
        } else {
            ios17OpticalSurface
        }
        #else
        ios17OpticalSurface
        #endif
    }

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    @ViewBuilder
    private var nativeIOS26GlassShape: some View {
        let baseGlass: Glass = (variant == .regular) ? .regular : .clear
        let calibratedAlpha = (variant == .regular) ? min(0.46, tintOpacity * 0.72) : min(0.24, tintOpacity * 0.55)
        let tintedGlass: Glass = calibratedAlpha > 0.01 ? baseGlass.tint(tint.opacity(calibratedAlpha)) : baseGlass
        let finalGlass: Glass = interactive ? tintedGlass.interactive() : tintedGlass
        switch shapeKind {
        case .capsule:
            Capsule()
                .fill(Color.clear)
                .glassEffect(finalGlass, in: Capsule())
        case .circle:
            Circle()
                .fill(Color.clear)
                .glassEffect(finalGlass, in: Circle())
        case .roundedRect(let r):
            let s = RoundedRectangle(cornerRadius: r, style: .continuous)
            s.fill(Color.clear)
                .glassEffect(finalGlass, in: s)
        }
    }
    #endif

    @ViewBuilder
    private var ios17OpticalSurface: some View {
        if envObserver.isOpticalActive && LiquidGlassMetalEngine.shared.isReady {
            if isInsideContainer {
                GeometryReader { geo in
                    let frameInC = geo.frame(in: .named(containerSpaceName))
                    let radius = shapeKind.resolvedCornerRadius(for: frameInC.size)
                    Color.clear
                        .preference(
                            key: LiquidGlassMetaballPreferenceKey.self,
                            value: [
                                LiquidGlassChildShape(
                                    id: childID,
                                    rectInContainer: frameInC,
                                    cornerRadius: radius,
                                    activeWeight: (variant == .lens || isPressed) ? 1.0 : 0.0
                                )
                            ]
                        )
                }
            } else if backdropMode == .systemMaterial {
                // Sheet/list floating pill: native UIVisualEffectView blur + 120fps smooth band-limited rim (0 IOSurface, 0 CADisplayLink!)
                ZStack {
                    cleanFrostedFallback
                    LiquidGlassDarkChromeLayer(
                        shapeKind: shapeKind,
                        isPressed: isPressed,
                        isActiveBoost: variant == .clear,
                        elevation: LiquidGlassSpec.spec(for: role).darkChromeElevation
                    )
                    .blendMode(.plusLighter)
                    .opacity(0.42)
                }
                .allowsHitTesting(false)
            } else {
                // Hybrid Always-On 120 FPS Dark-Chrome Crystal Base + Lazy Live-Backdrop IOSurface Refraction Overlay!
                // - Over #000000 chrome: dark-chrome SwiftUI shader renders at 120 FPS (0 IOSurface VRAM, NEVER disappears!).
                // - Over live camera/photo: IOSurface layer seamlessly renders real Snell+Cauchy refraction on top!
                ZStack {
                    LiquidGlassDarkChromeLayer(
                        shapeKind: shapeKind,
                        isPressed: isPressed,
                        isActiveBoost: variant == .clear,
                        elevation: LiquidGlassSpec.spec(for: role).darkChromeElevation
                    )
                    .opacity(isLiveIOSurfaceCovering ? 0.0 : 1.0)

                    LiquidGlassIOSurfaceRepresentable(
                        role: role,
                        variant: variant,
                        tint: tint,
                        tintOpacity: tintOpacity,
                        borderOpacity: borderOpacity,
                        shapeKind: shapeKind,
                        backdropMode: backdropMode,
                        explicitCapsules: nil,
                        metaballSmoothK: 0.0,
                        isPressed: isPressed,
                        dragNormalized: dragNormalized,
                        rippleRequestID: rippleRequestID,
                        rippleOrigin: rippleOrigin,
                        onLiveCoverageChanged: { covering in
                            if isLiveIOSurfaceCovering != covering {
                                var tx = Transaction()
                                tx.disablesAnimations = true
                                withTransaction(tx) {
                                    isLiveIOSurfaceCovering = covering
                                }
                            }
                        }
                    )
                }
                .allowsHitTesting(false)
            }
        } else {
            cleanFrostedFallback
        }
    }

    @ViewBuilder
    private var cleanFrostedFallback: some View {
        let fallbackTint = min(0.38, tintOpacity * 0.70)
        let rimGradient = LinearGradient(
            colors: [
                Color.white.opacity(0.28),
                Color.white.opacity(0.05),
                Color.white.opacity(0.14)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        switch shapeKind {
        case .capsule:
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay(Capsule().fill(tint.opacity(fallbackTint)))
                .overlay(Capsule().strokeBorder(rimGradient, lineWidth: 0.65))
        case .circle:
            Circle()
                .fill(.ultraThinMaterial)
                .overlay(Circle().fill(tint.opacity(fallbackTint)))
                .overlay(Circle().strokeBorder(rimGradient, lineWidth: 0.65))
        case .roundedRect(let r):
            let s = RoundedRectangle(cornerRadius: r, style: .continuous)
            s.fill(.ultraThinMaterial)
                .overlay(s.fill(tint.opacity(fallbackTint)))
                .overlay(s.strokeBorder(rimGradient, lineWidth: 0.65))
        }
    }
}

// MARK: - Interactive View Modifier (`.alignLiquidGlass(...)`)

private struct AlignLiquidGlassModifier: ViewModifier {
    let role: LiquidGlassRole
    let variant: LiquidGlassOpticalVariant
    let tint: Color
    let tintOpacity: Double
    let shapeKind: LiquidGlassShapeKind
    let interactive: Bool
    let backdropMode: LiquidGlassBackdropMode

    @ObservedObject private var envObserver = LiquidGlassEnvironmentObserver.shared
    @State private var isPressed: Bool = false
    @State private var dragNormalized: CGSize = .zero
    @State private var rippleID: Int = 0
    @State private var rippleOrigin: CGPoint = .zero

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let baseGlass: Glass = (variant == .regular) ? .regular : .clear
            let calibratedAlpha = (variant == .regular) ? min(0.46, tintOpacity * 0.72) : min(0.24, tintOpacity * 0.55)
            let tinted: Glass = calibratedAlpha > 0.01 ? baseGlass.tint(tint.opacity(calibratedAlpha)) : baseGlass
            let finalGlass: Glass = interactive ? tinted.interactive() : tinted
            switch shapeKind {
            case .capsule:
                content.glassEffect(finalGlass, in: Capsule())
            case .circle:
                content.glassEffect(finalGlass, in: Circle())
            case .roundedRect(let r):
                content.glassEffect(finalGlass, in: RoundedRectangle(cornerRadius: r, style: .continuous))
            }
        } else {
            ios17Body(content)
        }
        #else
        ios17Body(content)
        #endif
    }

    @ViewBuilder
    private func ios17Body(_ content: Content) -> some View {
        let motionAllowed = !envObserver.isReduceMotionEnabled
        let base = content
            .background(
                LiquidGlassBackgroundSurface(
                    role: role,
                    variant: variant,
                    tint: tint,
                    tintOpacity: tintOpacity,
                    borderOpacity: 0.0,
                    shapeKind: shapeKind,
                    interactive: interactive,
                    backdropMode: backdropMode,
                    isPressed: isPressed,
                    dragNormalized: dragNormalized,
                    rippleRequestID: rippleID,
                    rippleOrigin: rippleOrigin
                )
            )
            .scaleEffect(
                x: (interactive && isPressed && motionAllowed) ? 1.028 + abs(dragNormalized.width) * 0.018 : 1.0,
                y: (interactive && isPressed && motionAllowed) ? 1.028 - abs(dragNormalized.width) * 0.010 : 1.0
            )
            .animation(.spring(response: 0.24, dampingFraction: 0.68), value: isPressed)

        if interactive && envObserver.isOpticalActive && motionAllowed {
            base.simultaneousGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        if !isPressed {
                            isPressed = true
                            rippleOrigin = value.location
                            rippleID &+= 1
                        }
                        dragNormalized = CGSize(
                            width: max(-1.0, min(1.0, value.translation.width / 48.0)),
                            height: max(-1.0, min(1.0, value.translation.height / 48.0))
                        )
                    }
                    .onEnded { _ in
                        isPressed = false
                        dragNormalized = .zero
                    }
            )
        } else {
            base
        }
    }
}

public extension View {
    func alignLiquidGlass(
        _ variant: LiquidGlassOpticalVariant = .regular,
        role: LiquidGlassRole = .floatingHudCapsule,
        tint: Color = AlignTheme.studioGlassTint,
        tintOpacity: Double = 0.24,
        in shape: LiquidGlassShapeKind = .capsule,
        interactive: Bool = false,
        backdrop: LiquidGlassBackdropMode = .automatic
    ) -> some View {
        modifier(
            AlignLiquidGlassModifier(
                role: role,
                variant: variant,
                tint: tint,
                tintOpacity: tintOpacity,
                shapeKind: shape,
                interactive: interactive,
                backdropMode: backdrop
            )
        )
    }

    @ViewBuilder
    func alignLiquidGlassID<ID: Hashable & Sendable>(_ id: ID, in namespace: Namespace.ID) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffectID(id, in: namespace)
        } else {
            self
        }
        #else
        self
        #endif
    }

    @ViewBuilder
    func alignLiquidGlassUnion<ID: Hashable & Sendable>(id: ID, namespace: Namespace.ID) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffectUnion(id: id, namespace: namespace)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

// MARK: - Centralized Single-Clock Zero-CAMetalLayer IOSurface Coordinator (1 CADisplayLink + 1 MTLCommandBuffer/Frame!)

@MainActor
private final class LiquidGlassDisplayClock: NSObject {
    static let shared = LiquidGlassDisplayClock()

    private let surfaces = NSHashTable<LiquidGlassHostUIView>.weakObjects()
    private var displayLink: CADisplayLink?
    private var isAppActive: Bool = true
    private var lastTickTimestamp: CFTimeInterval = 0
    private var lastMotionGen: UInt64 = 0
    private var isMotionRegistered: Bool = false
    private var lastQualityTier: LiquidGlassQualityTier = .high

    private override init() {
        super.init()
        LiquidGlassMetalEngine.shared.setBackdropAvailableCallback {
            Task { @MainActor in
                LiquidGlassDisplayClock.shared.wakeForBackdropOrStateChange()
            }
        }
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(handleWillResignActive), name: UIApplication.willResignActiveNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleDidEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleWillEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleDidBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleStaticBackdropUpdated), name: LiquidGlassMetalEngine.staticBackdropDidUpdateNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleEnvironmentChanged), name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleEnvironmentChanged), name: Notification.Name.NSProcessInfoPowerStateDidChange, object: nil)
    }

    func register(_ view: LiquidGlassHostUIView) {
        if !surfaces.contains(view) {
            surfaces.add(view)
        }
        syncMotionSubscription()
        wake()
    }

    func unregister(_ view: LiquidGlassHostUIView) {
        surfaces.remove(view)
        syncMotionSubscription()
        if surfaces.allObjects.isEmpty {
            pauseDisplayLink()
        }
    }

    func wake() {
        guard isAppActive, !surfaces.allObjects.isEmpty else { return }
        ensureDisplayLink()
        displayLink?.isPaused = false
    }

    func wakeForBackdropOrStateChange() {
        for view in surfaces.allObjects {
            view.markNeedsForceDraw()
        }
        wake()
    }

    private func syncMotionSubscription() {
        let hasActive = !surfaces.allObjects.isEmpty && isAppActive && !LiquidGlassRuntime.isReduceMotionEnabled
        if hasActive && !isMotionRegistered {
            isMotionRegistered = true
            LiquidGlassMotionBroker.shared.registerSurface()
        } else if !hasActive && isMotionRegistered {
            isMotionRegistered = false
            LiquidGlassMotionBroker.shared.unregisterSurface()
        }
    }

    private func ensureDisplayLink() {
        let tier = LiquidGlassMetalEngine.shared.currentQualityTier
        if let link = displayLink {
            if tier != lastQualityTier {
                lastQualityTier = tier
                let prefFPS: Float = (tier == .high) ? 60 : 30
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: prefFPS, preferred: prefFPS)
            }
            return
        }
        lastQualityTier = tier
        let link = CADisplayLink(target: self, selector: #selector(handleTick(_:)))
        let prefFPS: Float = (tier == .high) ? 60 : 30
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: prefFPS, preferred: prefFPS)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func pauseDisplayLink() {
        displayLink?.isPaused = true
        lastTickTimestamp = 0
    }

    @objc private func handleWillResignActive() {
        isAppActive = false
        pauseDisplayLink()
        syncMotionSubscription()
    }

    @objc private func handleDidEnterBackground() {
        isAppActive = false
        pauseDisplayLink()
        syncMotionSubscription()
    }

    @objc private func handleWillEnterForeground() {
        isAppActive = true
        syncMotionSubscription()
        wakeForBackdropOrStateChange()
    }

    @objc private func handleDidBecomeActive() {
        isAppActive = true
        syncMotionSubscription()
        wakeForBackdropOrStateChange()
    }

    @objc nonisolated private func handleStaticBackdropUpdated() {
        Task { @MainActor [weak self] in
            self?.wakeForBackdropOrStateChange()
        }
    }

    @objc nonisolated private func handleEnvironmentChanged() {
        Task { @MainActor [weak self] in
            self?.ensureDisplayLink()
            self?.wakeForBackdropOrStateChange()
        }
    }

    @objc private func handleTick(_ link: CADisplayLink) {
        guard isAppActive else {
            pauseDisplayLink()
            return
        }

        let visibleViews = surfaces.allObjects.filter { $0.isReadyForEvaluation }
        if visibleViews.isEmpty {
            pauseDisplayLink()
            return
        }

        let dt: Float
        if lastTickTimestamp > 0 {
            dt = Float(max(1.0 / 240.0, min(1.0 / 15.0, link.timestamp - lastTickTimestamp)))
        } else {
            dt = 1.0 / 60.0
        }
        lastTickTimestamp = link.timestamp

        let motionSample = LiquidGlassMotionBroker.shared.currentSample()
        let motionChanged = (motionSample.generation != lastMotionGen)
        if motionChanged {
            lastMotionGen = motionSample.generation
        }

        // Authoritative consumer check straight from live weak table (zero drift-prone integer counter!)
        let engine = LiquidGlassMetalEngine.shared
        let anyWantsLiveBackdrop = visibleViews.contains { $0.wantsLiveBackdrop }
        if anyWantsLiveBackdrop {
            engine.refreshCameraBackdropIfNeeded(hasVisibleConsumers: true)
        }
        let bkgSnap = engine.currentBackdropSnapshot()
        let cameraFeedAlive = anyWantsLiveBackdrop && engine.hasLiveCameraProvider

        var pendingDraws: [LiquidGlassHostUIView.PendingIOSurfaceDraw] = []
        pendingDraws.reserveCapacity(visibleViews.count)
        var anyContinuousAnimation = false

        for view in visibleViews {
            let outcome = view.prepareFrame(
                dt: dt,
                motionSample: motionSample,
                motionChanged: motionChanged,
                backdrop: bkgSnap,
                qualityTier: engine.currentQualityTier
            )
            if outcome.needsContinuousClock {
                anyContinuousAnimation = true
            }
            if let draw = outcome.draw {
                pendingDraws.append(draw)
            }
        }

        // Encode ALL dirty live-refraction surfaces into ONE SINGLE batched MTLCommandBuffer targeting their IOSurfaces!
        if !pendingDraws.isEmpty {
            if let cmdBuf = engine.makeBatchCommandBuffer() {
                let batchStart = CACurrentMediaTime()
                for item in pendingDraws {
                    engine.encodeGlass(
                        into: cmdBuf,
                        targetTexture: item.targetTexture,
                        uniforms: item.uniforms,
                        backdrop: bkgSnap
                    )
                }
                let capturedItems = pendingDraws
                cmdBuf.addCompletedHandler { completedBuf in
                    let elapsedMs = (CACurrentMediaTime() - batchStart) * 1000.0
                    let succeeded = (completedBuf.status == .completed && completedBuf.error == nil)
                    if !succeeded {
                        LiquidGlassDiagnostics.shared.trackLifecycleEdge("CMD_ERROR", detail: "batchGlass status=\(completedBuf.status.rawValue)")
                    } else {
                        LiquidGlassDiagnostics.shared.trackBatchRender(surfaceCount: capturedItems.count, elapsedMs: elapsedMs)
                    }
                    Task { @MainActor in
                        for item in capturedItems {
                            if let host = item.hostView {
                                host.finishBatchCommit(
                                    surfacePair: item.surfacePair,
                                    slotIndex: item.slotIndex,
                                    expectedPairID: item.pairObjectID,
                                    succeeded: succeeded
                                )
                            } else {
                                // Host view was torn down while GPU was in-flight -> recycle strictly now after GPU completion!
                                LiquidGlassMetalEngine.shared.recycleIOSurfacePair(item.surfacePair)
                            }
                        }
                        if !succeeded {
                            LiquidGlassDisplayClock.shared.wake()
                        }
                    }
                }
                cmdBuf.commit()
            } else {
                // Guarantee `isCommitInFlight` NEVER gets stuck true if command buffer creation was declined (e.g. backgrounding)!
                for item in pendingDraws {
                    item.hostView?.finishBatchCommit(
                        surfacePair: item.surfacePair,
                        slotIndex: item.slotIndex,
                        expectedPairID: item.pairObjectID,
                        succeeded: false
                    )
                }
            }
        }

        // Sleep cleanly (0% idle GPU) when nothing is animating and no live camera backdrop is active!
        if !anyContinuousAnimation && !cameraFeedAlive && pendingDraws.isEmpty {
            pauseDisplayLink()
        }
    }
}

// MARK: - UIKit Zero-CAMetalLayer Double-Buffered IOSurface Host (Lazy Allocation — 0 VRAM on Dark Chrome!)

private struct LiquidGlassIOSurfaceRepresentable: UIViewRepresentable {
    let role: LiquidGlassRole
    let variant: LiquidGlassOpticalVariant
    let tint: Color
    let tintOpacity: Double
    let borderOpacity: Double
    let shapeKind: LiquidGlassShapeKind
    let backdropMode: LiquidGlassBackdropMode
    let explicitCapsules: [NLGCapsuleDescC]?
    let metaballSmoothK: Float
    let isPressed: Bool
    let dragNormalized: CGSize
    let rippleRequestID: Int
    let rippleOrigin: CGPoint
    let onLiveCoverageChanged: ((Bool) -> Void)?

    func makeUIView(context: Context) -> LiquidGlassHostUIView {
        let view = LiquidGlassHostUIView(role: role, shapeKind: shapeKind, variant: variant)
        view.onLiveCoverageChanged = onLiveCoverageChanged
        applyConfig(to: view)
        return view
    }

    func updateUIView(_ uiView: LiquidGlassHostUIView, context: Context) {
        uiView.onLiveCoverageChanged = onLiveCoverageChanged
        applyConfig(to: uiView)
    }

    static func dismantleUIView(_ uiView: LiquidGlassHostUIView, coordinator: ()) {
        uiView.teardown()
    }

    private func applyConfig(to view: LiquidGlassHostUIView) {
        let uiColor = UIColor(tint)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        uiColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        view.updateConfiguration(
            variant: variant,
            tintRGB: SIMD3<Float>(Float(r), Float(g), Float(b)),
            baseTintOpacity: Float(tintOpacity),
            borderOpacity: Float(borderOpacity),
            shapeKind: shapeKind,
            backdropMode: backdropMode,
            explicitCapsules: explicitCapsules,
            metaballSmoothK: metaballSmoothK,
            isPressed: isPressed,
            dragNormalized: dragNormalized,
            rippleRequestID: rippleRequestID,
            rippleOrigin: rippleOrigin
        )
    }
}

@MainActor
private final class LiquidGlassHostUIView: UIView {
    /// Extra outer margin (points) around bounds so soft floating ambient drop shadows NEVER clip!
    private static let shadowPadPt: CGFloat = 8.0

    private let hostID: String = String(UUID().uuidString.prefix(8))
    private let role: LiquidGlassRole
    private let glassContentLayer = CALayer()
    private var ioSurfacePair: LiquidGlassIOSurfacePair? = nil
    private var isCommitInFlight: Bool = false

    private var physicsState = NLGPhysicsStateC()
    private var opticalProfile = NLGOpticalProfileC()
    private var lastBackdropGen: UInt64 = 0
    private var lastRippleRequestID: Int = 0
    private var lastRenderedWindowOrigin: CGPoint = .zero
    private var currentCanvasRect: CGRect = .zero
    private var currentDisplayScale: CGFloat = 3.0

    private var variant: LiquidGlassOpticalVariant = .regular
    private var tintRGB = SIMD3<Float>(0, 0, 0)
    private var baseTintOpacity: Float = 0.24
    private var borderOpacity: Float = 0.0
    private var shapeKind: LiquidGlassShapeKind = .capsule
    private var backdropMode: LiquidGlassBackdropMode = .automatic
    private var explicitCapsules: [NLGCapsuleDescC]? = nil
    private var metaballSmoothK: Float = 0.0

    private var isLockedTierA: Bool = false
    private var isTornDown: Bool = false
    private var needsForceDraw: Bool = true
    private var hasPresentedLiveFrame: Bool = false
    var onLiveCoverageChanged: ((Bool) -> Void)?

    var isReadyForEvaluation: Bool {
        !isTornDown && window != nil && !isHidden && alpha > 0.01 && bounds.width > 1 && bounds.height > 1
    }

    var wantsLiveBackdrop: Bool {
        backdropMode != .systemMaterial
    }

    init(role: LiquidGlassRole, shapeKind: LiquidGlassShapeKind, variant: LiquidGlassOpticalVariant) {
        self.role = role
        self.shapeKind = shapeKind
        self.variant = variant
        super.init(frame: .zero)
        commonInit()
    }

    required init?(coder: NSCoder) {
        self.role = .floatingHudCapsule
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        clipsToBounds = false

        nlg_state_init(&physicsState, variant.rawValue)
        nlg_get_optical_profile(variant.rawValue, &opticalProfile)

        glassContentLayer.isOpaque = false
        glassContentLayer.contentsGravity = .resize
        glassContentLayer.opacity = 0.0 // Invisible until Tier A live refraction (or metaball) completes a verified frame!
        glassContentLayer.contentsScale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0
        layer.addSublayer(glassContentLayer)

        LiquidGlassDiagnostics.shared.trackHostCreated(
            id: hostID,
            role: role.rawValue,
            shape: shapeKind.debugLabel,
            variant: variant.rawValue
        )
    }

    func teardown() {
        guard !isTornDown else { return }
        isTornDown = true
        LiquidGlassDisplayClock.shared.unregister(self)
        releaseIOSurfacePair(reason: "teardown")
        LiquidGlassDiagnostics.shared.trackHostDestroyed(id: hostID, role: role.rawValue)
    }

    func markNeedsForceDraw() {
        needsForceDraw = true
    }

    private func releaseIOSurfacePair(reason: String) {
        if let oldPair = ioSurfacePair {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            glassContentLayer.opacity = 0.0
            glassContentLayer.contents = nil
            CATransaction.commit()
            ioSurfacePair = nil
            hasPresentedLiveFrame = false
            // Recycle immediately ONLY when no GPU command buffer is referencing `oldPair`!
            // If `isCommitInFlight`, `PendingIOSurfaceDraw` retains `oldPair` and recycles it in `finishBatchCommit` after GPU completion.
            if !isCommitInFlight {
                LiquidGlassMetalEngine.shared.recycleIOSurfacePair(oldPair)
            }
            if reason != "teardown" {
                onLiveCoverageChanged?(false)
            }
            LiquidGlassDiagnostics.shared.record(
                event: "IOSURF_RELEASE",
                elementID: hostID,
                detail: "role=\(role.rawValue) reason=\(reason)"
            )
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard !isTornDown else { return }
        if window != nil {
            needsForceDraw = true
            LiquidGlassDisplayClock.shared.register(self)
            LiquidGlassDiagnostics.shared.record(
                event: "WINDOW_ATTACH",
                elementID: hostID,
                detail: "role=\(role.rawValue) bounds=\(Int(bounds.width))x\(Int(bounds.height))"
            )
            syncCanvasGeometry()
        } else {
            LiquidGlassDisplayClock.shared.unregister(self)
            LiquidGlassDiagnostics.shared.record(
                event: "WINDOW_DETACH",
                elementID: hostID,
                detail: "role=\(role.rawValue)"
            )
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 1, bounds.height > 1 else { return }
        syncCanvasGeometry()
        needsForceDraw = true
        LiquidGlassDisplayClock.shared.wake()
    }

    private func syncCanvasGeometry() {
        let scale = window?.windowScene?.screen.scale ?? (traitCollection.displayScale > 0 ? traitCollection.displayScale : 3.0)
        currentDisplayScale = max(1.0, scale)
        let pad = Self.shadowPadPt
        // Snap expanded canvas frame strictly to physical display pixel boundaries -> zero subpixel blur/aliasing!
        let snappedX = ((bounds.minX - pad) * scale).rounded() / scale
        let snappedY = ((bounds.minY - pad) * scale).rounded() / scale
        let snappedW = ((bounds.width + pad * 2.0) * scale).rounded() / scale
        let snappedH = ((bounds.height + pad * 2.0) * scale).rounded() / scale
        let snappedFrame = CGRect(x: snappedX, y: snappedY, width: snappedW, height: snappedH)

        if snappedFrame != currentCanvasRect || glassContentLayer.contentsScale != scale {
            currentCanvasRect = snappedFrame
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            glassContentLayer.frame = snappedFrame
            glassContentLayer.contentsScale = scale
            CATransaction.commit()
        }
    }

    func updateConfiguration(
        variant: LiquidGlassOpticalVariant,
        tintRGB: SIMD3<Float>,
        baseTintOpacity: Float,
        borderOpacity: Float,
        shapeKind: LiquidGlassShapeKind,
        backdropMode: LiquidGlassBackdropMode,
        explicitCapsules: [NLGCapsuleDescC]?,
        metaballSmoothK: Float,
        isPressed: Bool,
        dragNormalized: CGSize,
        rippleRequestID: Int,
        rippleOrigin: CGPoint
    ) {
        if self.variant != variant {
            self.variant = variant
            nlg_get_optical_profile(variant.rawValue, &opticalProfile)
            needsForceDraw = true
        }
        if self.tintRGB != tintRGB || abs(self.baseTintOpacity - baseTintOpacity) > 1e-3 {
            self.tintRGB = tintRGB
            self.baseTintOpacity = baseTintOpacity
            physicsState.adaptiveTintOpacity = baseTintOpacity
            needsForceDraw = true
        }
        self.borderOpacity = borderOpacity
        if self.shapeKind != shapeKind {
            self.shapeKind = shapeKind
            needsForceDraw = true
        }
        if self.backdropMode != backdropMode {
            self.backdropMode = backdropMode
            isLockedTierA = false
            needsForceDraw = true
        }
        if self.explicitCapsules != explicitCapsules || abs(self.metaballSmoothK - metaballSmoothK) > 1e-3 {
            self.explicitCapsules = explicitCapsules
            self.metaballSmoothK = metaballSmoothK
            needsForceDraw = true
        }

        nlg_set_interaction(&physicsState, isPressed ? 1 : 0, Float(dragNormalized.width), Float(dragNormalized.height))
        if rippleRequestID != lastRippleRequestID {
            lastRippleRequestID = rippleRequestID
            let pad = Float(Self.shadowPadPt)
            nlg_trigger_ripple(&physicsState, Float(rippleOrigin.x) + pad, Float(rippleOrigin.y) + pad, 0.88)
            needsForceDraw = true
        }
        if physicsState.needsRedraw != 0 || needsForceDraw {
            LiquidGlassDisplayClock.shared.wake()
        }
    }

    struct PendingIOSurfaceDraw: @unchecked Sendable {
        weak var hostView: LiquidGlassHostUIView?
        let surfacePair: LiquidGlassIOSurfacePair // Keeps pair alive strictly until GPU addCompletedHandler completes!
        let slotIndex: Int
        let pairObjectID: ObjectIdentifier
        let targetTexture: MTLTexture
        let uniforms: NLGFragmentUniformsMetal
    }

    struct FrameOutcome {
        let needsContinuousClock: Bool
        let draw: PendingIOSurfaceDraw?
    }

    func prepareFrame(
        dt: Float,
        motionSample: (gravity: SIMD3<Float>, generation: UInt64),
        motionChanged: Bool,
        backdrop bkgSnap: LiquidGlassMetalEngine.BackdropSnapshot,
        qualityTier: LiquidGlassQualityTier
    ) -> FrameOutcome {
        guard isReadyForEvaluation, let win = window, LiquidGlassMetalEngine.shared.device != nil else {
            return FrameOutcome(needsContinuousClock: false, draw: nil)
        }

        if currentCanvasRect.width < 2 || currentCanvasRect.height < 2 {
            syncCanvasGeometry()
        }

        let viewFrameInWindow = convert(bounds, to: win)

        // Hysteresis check: does this surface currently overlap the live camera / photo backdrop?
        let prevTierA = isLockedTierA
        let canUseTierA: Bool = {
            guard backdropMode != .systemMaterial,
                  bkgSnap.sharpTex != nil,
                  bkgSnap.windowRect.width > 32,
                  bkgSnap.windowRect.height > 32 else {
                isLockedTierA = false
                return false
            }
            let inter = viewFrameInWindow.intersection(bkgSnap.windowRect)
            let viewArea = max(1.0, viewFrameInWindow.width * viewFrameInWindow.height)
            let overlapFrac = (inter.isNull ? 0.0 : (inter.width * inter.height)) / viewArea
            if isLockedTierA {
                if overlapFrac < 0.14 { isLockedTierA = false }
            } else {
                if overlapFrac >= 0.32 { isLockedTierA = true }
            }
            return isLockedTierA
        }()

        let needsIOSurfaceRender = canUseTierA || (explicitCapsules != nil)

        if prevTierA != canUseTierA {
            LiquidGlassDiagnostics.shared.record(
                event: "MODE_CHANGE",
                elementID: hostID,
                detail: "role=\(role.rawValue) tierA=\(prevTierA)->\(canUseTierA) bkgRect=\(Int(bkgSnap.windowRect.width))x\(Int(bkgSnap.windowRect.height))"
            )
            needsForceDraw = true
        }

        // Fast path over #000000 chrome: release IOSurface (0 VRAM!) and let 120 FPS SwiftUI dark-chrome shader handle it cleanly!
        if !needsIOSurfaceRender {
            releaseIOSurfacePair(reason: "dark_chrome_fastpath")
            return FrameOutcome(needsContinuousClock: false, draw: nil)
        }

        // Skip queuing a second write if a previous batched command buffer for this surface is still in-flight
        if isCommitInFlight {
            return FrameOutcome(needsContinuousClock: true, draw: nil)
        }

        if motionChanged {
            nlg_update_gyro_gravity(&physicsState, motionSample.gravity.x, motionSample.gravity.y, motionSample.gravity.z, dt)
        }
        let stillAnimating = nlg_step_physics(&physicsState, dt) != 0

        let movedInWindow = abs(viewFrameInWindow.origin.x - lastRenderedWindowOrigin.x) > 0.35
            || abs(viewFrameInWindow.origin.y - lastRenderedWindowOrigin.y) > 0.35

        let backdropChanged = canUseTierA && (bkgSnap.generation != lastBackdropGen)
        if backdropChanged {
            lastBackdropGen = bkgSnap.generation
        }

        let needsDrawNow = needsForceDraw || !hasPresentedLiveFrame || stillAnimating || motionChanged || backdropChanged || movedInWindow
        if !needsDrawNow {
            return FrameOutcome(needsContinuousClock: canUseTierA && bkgSnap.isLiveCamera, draw: nil)
        }

        // Ensure pixel-snapped double-buffered IOSurface pair matches current Retina dimensions
        let scale = currentDisplayScale
        let pxW = max(4, Int((currentCanvasRect.width * scale).rounded()))
        let pxH = max(4, Int((currentCanvasRect.height * scale).rounded()))

        if ioSurfacePair == nil || ioSurfacePair?.width != pxW || ioSurfacePair?.height != pxH {
            if let oldPair = ioSurfacePair {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                glassContentLayer.contents = nil
                CATransaction.commit()
                ioSurfacePair = nil
                LiquidGlassMetalEngine.shared.recycleIOSurfacePair(oldPair)
            }
            guard let freshPair = LiquidGlassMetalEngine.shared.acquireIOSurfacePair(width: pxW, height: pxH) else {
                LiquidGlassDiagnostics.shared.record(event: "IOSURF_FAIL", elementID: hostID, detail: "px=\(pxW)x\(pxH)")
                return FrameOutcome(needsContinuousClock: false, draw: nil)
            }
            ioSurfacePair = freshPair
            LiquidGlassDiagnostics.shared.record(
                event: "IOSURF_ACQUIRE",
                elementID: hostID,
                detail: "role=\(role.rawValue) px=\(pxW)x\(pxH) scale=\(scale)"
            )
        }

        guard let pair = ioSurfacePair else {
            return FrameOutcome(needsContinuousClock: false, draw: nil)
        }

        let target = pair.nextWriteTarget()
        isCommitInFlight = true
        needsForceDraw = false
        lastRenderedWindowOrigin = viewFrameInWindow.origin

        let canvasOriginInWin = convert(currentCanvasRect.origin, to: win)
        let padOffsetX = Float(bounds.minX - currentCanvasRect.minX)
        let padOffsetY = Float(bounds.minY - currentCanvasRect.minY)

        var u = NLGFragmentUniformsMetal()
        let qualityHigh: Float = (qualityTier == .high) ? 1.0 : 0.0
        u.viewSizeAndScreen = SIMD4<Float>(
            Float(currentCanvasRect.width),
            Float(currentCanvasRect.height),
            Float(max(1.0, bkgSnap.windowRect.width)),
            Float(max(1.0, bkgSnap.windowRect.height))
        )
        u.windowFrameInBkg = SIMD4<Float>(
            Float(canvasOriginInWin.x - bkgSnap.windowRect.origin.x),
            Float(canvasOriginInWin.y - bkgSnap.windowRect.origin.y),
            canUseTierA ? 1.0 : 0.0,
            qualityHigh
        )
        u.opticalA = SIMD4<Float>(
            opticalProfile.ior,
            opticalProfile.dispersion,
            opticalProfile.roughness,
            opticalProfile.bevelWidthPt
        )
        u.opticalB = SIMD4<Float>(
            opticalProfile.thicknessPt,
            opticalProfile.magnify,
            opticalProfile.specularBoost,
            opticalProfile.causticBoost
        )
        let effTintAlpha: Float = (variant == .regular) ? baseTintOpacity : min(baseTintOpacity, 0.24)
        u.tintRGBA = SIMD4<Float>(tintRGB.x, tintRGB.y, tintRGB.z, effTintAlpha)
        u.lightAndPress = SIMD4<Float>(
            physicsState.lightX,
            physicsState.lightY,
            physicsState.lightZ,
            physicsState.pressSpringPos
        )

        let capsulesList: [NLGCapsuleDescC]
        if let explicit = explicitCapsules, !explicit.isEmpty {
            capsulesList = explicit.map { c in
                NLGCapsuleDescC(
                    centerX: c.centerX + padOffsetX,
                    centerY: c.centerY + padOffsetY,
                    halfW: c.halfW,
                    halfH: c.halfH,
                    cornerRadius: c.cornerRadius,
                    activeWeight: c.activeWeight
                )
            }
        } else {
            let r = shapeKind.resolvedCornerRadius(for: bounds.size)
            capsulesList = [
                NLGCapsuleDescC(
                    centerX: Float(bounds.width * 0.5) + padOffsetX,
                    centerY: Float(bounds.height * 0.5) + padOffsetY,
                    halfW: Float(max(1.0, bounds.width * 0.5)),
                    halfH: Float(max(1.0, bounds.height * 0.5)),
                    cornerRadius: Float(max(0.0, r)),
                    activeWeight: (variant == .lens) ? 1.0 : 0.0
                )
            ]
        }

        u.stretchAndMeta = SIMD4<Float>(
            physicsState.stretchXPos,
            physicsState.stretchYPos,
            metaballSmoothK,
            Float(min(8, capsulesList.count))
        )
        u.extraFlags = SIMD4<Float>(
            Float(physicsState.activeRippleCount),
            Float(variant.rawValue),
            canUseTierA ? 0.0 : 1.0,
            0.0
        )
        u.renderMetrics = SIMD4<Float>(
            Float(1.0 / scale),
            Float(Self.shadowPadPt),
            LiquidGlassSpec.spec(for: role).darkChromeElevation,
            0.0
        )

        withUnsafeMutablePointer(to: &u.capsulesXYWH) { xywhPtr in
            xywhPtr.withMemoryRebound(to: SIMD4<Float>.self, capacity: 8) { arr in
                for i in 0..<min(8, capsulesList.count) {
                    let c = capsulesList[i]
                    arr[i] = SIMD4<Float>(c.centerX, c.centerY, c.halfW, c.halfH)
                }
            }
        }
        withUnsafeMutablePointer(to: &u.capsulesRadAct) { radPtr in
            radPtr.withMemoryRebound(to: SIMD4<Float>.self, capacity: 8) { arr in
                for i in 0..<min(8, capsulesList.count) {
                    let c = capsulesList[i]
                    arr[i] = SIMD4<Float>(c.cornerRadius, c.activeWeight, 0, 0)
                }
            }
        }

        let rippleList = [physicsState.ripples.0, physicsState.ripples.1, physicsState.ripples.2, physicsState.ripples.3]
        withUnsafeMutablePointer(to: &u.ripplePosAgeAmp) { posPtr in
            posPtr.withMemoryRebound(to: SIMD4<Float>.self, capacity: 4) { arr in
                for i in 0..<4 {
                    let rp = rippleList[i]
                    arr[i] = SIMD4<Float>(rp.originX, rp.originY, rp.ageSec, rp.amplitude)
                }
            }
        }
        withUnsafeMutablePointer(to: &u.rippleWaveParams) { wpPtr in
            wpPtr.withMemoryRebound(to: SIMD4<Float>.self, capacity: 4) { arr in
                for i in 0..<4 {
                    let rp = rippleList[i]
                    arr[i] = SIMD4<Float>(rp.speedPtPerSec, rp.waveK, rp.decayAlpha, rp.ringBeta)
                }
            }
        }

        return FrameOutcome(
            needsContinuousClock: stillAnimating || (canUseTierA && bkgSnap.isLiveCamera),
            draw: PendingIOSurfaceDraw(
                hostView: self,
                surfacePair: pair,
                slotIndex: target.slotIndex,
                pairObjectID: ObjectIdentifier(pair),
                targetTexture: target.texture,
                uniforms: u
            )
        )
    }

    func finishBatchCommit(surfacePair: LiquidGlassIOSurfacePair, slotIndex: Int, expectedPairID: ObjectIdentifier, succeeded: Bool) {
        isCommitInFlight = false
        guard !isTornDown, let pair = ioSurfacePair, ObjectIdentifier(pair) == expectedPairID else {
            // Host was torn down or resized while GPU was in-flight -> recycle `surfacePair` safely now that GPU is done!
            LiquidGlassMetalEngine.shared.recycleIOSurfacePair(surfacePair)
            return
        }
        guard succeeded else {
            // Command buffer aborted (e.g. sudden background transition) -> keep old valid surface and force retry on foreground!
            needsForceDraw = true
            return
        }

        let surface = pair.promoteToDisplay(slotIndex: slotIndex)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glassContentLayer.contents = surface
        glassContentLayer.opacity = 1.0
        CATransaction.commit()

        if !hasPresentedLiveFrame {
            hasPresentedLiveFrame = true
            onLiveCoverageChanged?(true)
            LiquidGlassDiagnostics.shared.record(
                event: "READY_LIVE",
                elementID: hostID,
                detail: "role=\(role.rawValue) px=\(pair.width)x\(pair.height)"
            )
        }
    }
}
