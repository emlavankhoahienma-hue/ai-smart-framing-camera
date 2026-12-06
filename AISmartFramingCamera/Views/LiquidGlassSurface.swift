//
//  LiquidGlassSurface.swift
//  AISmartFramingCamera
//
//  Unified Apple-Calibrated Liquid Glass Surface, Single-Clock GPU Batcher & Sliding Tab Lens (v2 Rebuild):
//    - iOS 26+: 100% Native Apple Liquid Glass (`.glassEffect`, `GlassEffectContainer`, `.glassEffectID`, `.glassEffectUnion`).
//               Zero emulation code, zero C++/Metal overhead!
//    - iOS 17–18:
//      * ONE single centralized `LiquidGlassDisplayClock` (1 CADisplayLink + 1 batched MTLCommandBuffer per vsync!)
//      * Full native 3x Retina scale + 8pt unclipped floating ambient shadow margin + synchronous resize redraw (0 flicker!)
//      * Hysteresis-locked Tier A live camera/photo refraction (585x1040 crisp half-Retina backdrop) vs sleek Tier B glass
//      * 120 FPS SwiftUI `[[stitchable]]` `.layerEffect` (`LiquidGlassTabLensModifier`) for sliding crystal tab lens!
//      * Reusable `LiquidGlassTactileButtonStyle` for silky Apple spring press feedback on individual floating buttons.
//

import SwiftUI
import UIKit
import Metal
import QuartzCore
import simd

// MARK: - Public Configuration Types

public enum LiquidGlassBackdropMode: Sendable, Equatable {
    case automatic      // Tier A live backdrop whenever intersecting camera/photo viewport, sleek dark glass otherwise
    case liveBackdrop   // Prefer live camera/photo GPU refraction
    case systemMaterial // Native UIVisualEffectView blur + razor-thin Metal directional lip (best for scrolling lists)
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

/// Zero-gesture-conflict Liquid Glass `ButtonStyle` for floating camera buttons & orbs:
/// - iOS 26+: 100% native `.glassEffect(finalGlass.interactive(), in: shape)`
/// - iOS 17–18: feeds SwiftUI's native `configuration.isPressed` directly into C++20 spring meniscus
///   physics & capillary center ripple with zero `DragGesture` tap-swallowing conflict!
public struct LiquidGlassOrbButtonStyle: ButtonStyle {
    public let variant: LiquidGlassOpticalVariant
    public let tint: Color
    public let tintOpacity: Double
    public let shapeKind: LiquidGlassShapeKind
    public let backdropMode: LiquidGlassBackdropMode
    public let pressedScale: CGFloat

    public init(
        variant: LiquidGlassOpticalVariant = .regular,
        tint: Color = AlignTheme.studioGlassTint,
        tintOpacity: Double = 0.22,
        in shapeKind: LiquidGlassShapeKind = .circle,
        backdrop: LiquidGlassBackdropMode = .automatic,
        pressedScale: CGFloat = 0.92
    ) {
        self.variant = variant
        self.tint = tint
        self.tintOpacity = tintOpacity
        self.shapeKind = shapeKind
        self.backdropMode = backdrop
        self.pressedScale = pressedScale
    }

    public func makeBody(configuration: Configuration) -> some View {
        LiquidGlassOrbButtonBody(
            configuration: configuration,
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

// MARK: - 120 FPS Animatable SwiftUI `.layerEffect` Sliding Crystal Tab Lens (iOS 17–18)

/// Animatable modifier driving `ShaderLibrary.liquidGlassTabLens` smoothly at locked 60/120 FPS
/// on BOTH interactive finger drag AND tap spring transitions across `ẢNH | PRO | VIDEO`.
public struct LiquidGlassTabLensModifier: ViewModifier, Animatable {
    public var lensCenterX: CGFloat
    public var lensCenterY: CGFloat
    public var lensHalfWidth: CGFloat
    public var lensHalfHeight: CGFloat
    public var activeLift: CGFloat
    public var viewSize: CGSize
    public var lightDirXY: CGPoint
    public var isEnabled: Bool

    public var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get {
            AnimatablePair(lensCenterX, AnimatablePair(activeLift, lensHalfWidth))
        }
        set {
            lensCenterX = newValue.first
            activeLift = newValue.second.first
            lensHalfWidth = newValue.second.second
        }
    }

    public init(
        lensCenterX: CGFloat,
        lensCenterY: CGFloat,
        lensHalfWidth: CGFloat,
        lensHalfHeight: CGFloat,
        activeLift: CGFloat,
        viewSize: CGSize,
        lightDirXY: CGPoint = CGPoint(x: -0.46, y: -0.78),
        isEnabled: Bool = true
    ) {
        self.lensCenterX = lensCenterX
        self.lensCenterY = lensCenterY
        self.lensHalfWidth = lensHalfWidth
        self.lensHalfHeight = lensHalfHeight
        self.activeLift = activeLift
        self.viewSize = viewSize
        self.lightDirXY = lightDirXY
        self.isEnabled = isEnabled
    }

    @ViewBuilder
    public func body(content: Content) -> some View {
        if isEnabled && viewSize.width > 8 && viewSize.height > 8 {
            content.layerEffect(
                ShaderLibrary.liquidGlassTabLens(
                    .float2(Float(viewSize.width), Float(viewSize.height)),
                    .float2(Float(lensCenterX), Float(lensCenterY)),
                    .float2(Float(max(4, lensHalfWidth)), Float(max(4, lensHalfHeight))),
                    .float(Float(max(0, min(1, activeLift)))),
                    .float2(Float(lightDirXY.x), Float(lightDirXY.y))
                ),
                maxSampleOffset: CGSize(width: 24, height: 24)
            )
        } else {
            content
        }
    }
}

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

// MARK: - Unified Liquid Glass Container (iOS 26 Native GlassEffectContainer / iOS 17–18 Metal Metaball)

public struct LiquidGlassContainer<Content: View>: View {
    public let spacing: CGFloat
    public let variant: LiquidGlassOpticalVariant
    public let tint: Color
    public let tintOpacity: Double
    public let backdropMode: LiquidGlassBackdropMode
    private let content: () -> Content

    @State private var childShapes: [LiquidGlassChildShape] = []
    @State private var containerSpaceID: String = "LGContainer_\(UUID().uuidString)"
    @State private var prefVersion: Int = 0

    public init(
        spacing: CGFloat = 14,
        variant: LiquidGlassOpticalVariant = .regular,
        tint: Color = AlignTheme.studioGlassTint,
        tintOpacity: Double = 0.28,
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
        let _ = prefVersion
        return content()
            .environment(\.isInsideLiquidGlassContainer, true)
            .environment(\.liquidGlassContainerSpaceName, containerSpaceID)
            .coordinateSpace(name: containerSpaceID)
            .onPreferenceChange(LiquidGlassMetaballPreferenceKey.self) { next in
                if next != childShapes {
                    childShapes = next
                }
            }
            .background {
                if !childShapes.isEmpty && LiquidGlassRuntime.shouldRunOpticalEngine && LiquidGlassMetalEngine.shared.isReady {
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
                    LiquidGlassMetalRepresentable(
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
                        rippleOrigin: .zero
                    )
                    .allowsHitTesting(false)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: LiquidGlassRuntime.settingsDidChangeNotification)) { _ in
                prefVersion &+= 1
            }
    }
}

// MARK: - Standalone Liquid Glass Surface Background (Used by StudioGlassCapsule / RoundedSurface & .alignLiquidGlass)

public struct LiquidGlassBackgroundSurface: View {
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

    @Environment(\.isInsideLiquidGlassContainer) private var isInsideContainer
    @Environment(\.liquidGlassContainerSpaceName) private var containerSpaceName
    @State private var childID: String = UUID().uuidString
    @State private var prefVersion: Int = 0

    public init(
        variant: LiquidGlassOpticalVariant = .regular,
        tint: Color = AlignTheme.studioGlassTint,
        tintOpacity: Double = 0.28,
        borderOpacity: Double = 0.0,
        shapeKind: LiquidGlassShapeKind = .capsule,
        interactive: Bool = false,
        backdropMode: LiquidGlassBackdropMode = .automatic,
        isPressed: Bool = false,
        dragNormalized: CGSize = .zero,
        rippleRequestID: Int = 0,
        rippleOrigin: CGPoint = .zero
    ) {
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
        let _ = prefVersion
        if LiquidGlassRuntime.shouldRunOpticalEngine && LiquidGlassMetalEngine.shared.isReady {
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
            } else {
                LiquidGlassMetalRepresentable(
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
                    rippleOrigin: rippleOrigin
                )
                .allowsHitTesting(false)
                .onReceive(NotificationCenter.default.publisher(for: LiquidGlassRuntime.settingsDidChangeNotification)) { _ in
                    prefVersion &+= 1
                }
            }
        } else {
            cleanFrostedFallback
                .onReceive(NotificationCenter.default.publisher(for: LiquidGlassRuntime.settingsDidChangeNotification)) { _ in
                    prefVersion &+= 1
                }
        }
    }

    @ViewBuilder
    private var cleanFrostedFallback: some View {
        let fallbackTint = min(0.42, tintOpacity * 0.72)
        switch shapeKind {
        case .capsule:
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay(Capsule().fill(tint.opacity(fallbackTint)))
        case .circle:
            Circle()
                .fill(.ultraThinMaterial)
                .overlay(Circle().fill(tint.opacity(fallbackTint)))
        case .roundedRect(let r):
            let s = RoundedRectangle(cornerRadius: r, style: .continuous)
            s.fill(.ultraThinMaterial)
                .overlay(s.fill(tint.opacity(fallbackTint)))
        }
    }
}

// MARK: - Interactive View Modifier (`.alignLiquidGlass(...)`)

private struct AlignLiquidGlassModifier: ViewModifier {
    let variant: LiquidGlassOpticalVariant
    let tint: Color
    let tintOpacity: Double
    let shapeKind: LiquidGlassShapeKind
    let interactive: Bool
    let backdropMode: LiquidGlassBackdropMode

    @State private var isPressed: Bool = false
    @State private var dragNormalized: CGSize = .zero
    @State private var rippleID: Int = 0
    @State private var rippleOrigin: CGPoint = .zero

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            // 100% Native iOS 26 Liquid Glass (no gesture wrapper, no emulation state)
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
        let base = content
            .background(
                LiquidGlassBackgroundSurface(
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
                x: (interactive && isPressed) ? 1.032 + abs(dragNormalized.width) * 0.020 : 1.0,
                y: (interactive && isPressed) ? 1.032 - abs(dragNormalized.width) * 0.012 : 1.0
            )
            .animation(.spring(response: 0.24, dampingFraction: 0.68), value: isPressed)

        if interactive && LiquidGlassRuntime.shouldRunOpticalEngine {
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
    /// Applies unified Liquid Glass across iOS 17–26+:
    /// - iOS 26+: 100% Native Apple `.glassEffect(_:in:)` (zero emulation)
    /// - iOS 17–18: C++20 + Metal MSL 3.1 optical Snell/Cauchy/Fresnel refraction & fluid ripple engine
    func alignLiquidGlass(
        _ variant: LiquidGlassOpticalVariant = .regular,
        tint: Color = AlignTheme.studioGlassTint,
        tintOpacity: Double = 0.28,
        in shape: LiquidGlassShapeKind = .capsule,
        interactive: Bool = false,
        backdrop: LiquidGlassBackdropMode = .automatic
    ) -> some View {
        modifier(
            AlignLiquidGlassModifier(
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

// MARK: - Centralized Single-Clock Batched Metal Coordinator (1 CADisplayLink + 1 MTLCommandBuffer/Frame!)

@MainActor
private final class LiquidGlassDisplayClock: NSObject {
    static let shared = LiquidGlassDisplayClock()

    private let surfaces = NSHashTable<LiquidGlassHostUIView>.weakObjects()
    private var displayLink: CADisplayLink?
    private var isAppActive: Bool = true
    private var lastTickTimestamp: CFTimeInterval = 0
    private var lastMotionGen: UInt64 = 0
    private var isMotionRegistered: Bool = false

    private override init() {
        super.init()
        LiquidGlassMetalEngine.shared.setBackdropAvailableCallback {
            Task { @MainActor in
                LiquidGlassDisplayClock.shared.wakeForBackdropOrStateChange()
            }
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleWillResignActive),
            name: UIApplication.willResignActiveNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleStaticBackdropUpdated),
            name: LiquidGlassMetalEngine.staticBackdropDidUpdateNotification, object: nil
        )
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
        let hasActive = !surfaces.allObjects.isEmpty && isAppActive
        if hasActive && !isMotionRegistered {
            isMotionRegistered = true
            LiquidGlassMotionBroker.shared.registerSurface()
        } else if !hasActive && isMotionRegistered {
            isMotionRegistered = false
            LiquidGlassMotionBroker.shared.unregisterSurface()
        }
    }

    private func ensureDisplayLink() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(handleTick(_:)))
        let tier = LiquidGlassMetalEngine.shared.currentQualityTier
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

    @objc private func handleDidBecomeActive() {
        isAppActive = true
        syncMotionSubscription()
        wakeForBackdropOrStateChange()
    }

    @objc private func handleStaticBackdropUpdated() {
        wakeForBackdropOrStateChange()
    }

    @objc private func handleTick(_ link: CADisplayLink) {
        guard isAppActive else {
            pauseDisplayLink()
            return
        }

        let visibleViews = surfaces.allObjects.filter { $0.isDrawableReady }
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

        // 1. Poll CoreMotion gravity ONCE for all visible glass views
        let motionSample = LiquidGlassMotionBroker.shared.currentSample()
        let motionChanged = (motionSample.generation != lastMotionGen)
        if motionChanged {
            lastMotionGen = motionSample.generation
        }

        // 2. Refresh shared live camera backdrop ONCE for all visible glass views
        let engine = LiquidGlassMetalEngine.shared
        let anyWantsLiveBackdrop = visibleViews.contains { $0.wantsLiveBackdrop }
        if anyWantsLiveBackdrop {
            engine.refreshCameraBackdropIfNeeded()
        }
        let bkgSnap = engine.currentBackdropSnapshot()
        let cameraFeedAlive = anyWantsLiveBackdrop && engine.hasLiveCameraProvider

        // 3. Collect all surfaces that genuinely need a GPU draw this vsync
        var pendingDraws: [(drawable: CAMetalDrawable, uniforms: NLGFragmentUniformsMetal)] = []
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
            if let drawItem = outcome.drawItem {
                pendingDraws.append(drawItem)
            }
        }

        // 4. Encode ALL dirty surfaces into ONE SINGLE batched MTLCommandBuffer & commit ONCE!
        if !pendingDraws.isEmpty, let cmdBuf = engine.makeBatchCommandBuffer() {
            for item in pendingDraws {
                engine.encodeGlass(
                    into: cmdBuf,
                    drawable: item.drawable,
                    uniforms: item.uniforms,
                    backdrop: bkgSnap
                )
            }
            cmdBuf.commit()
        }

        // 5. Auto-sleep ONLY when truly idle AND not waiting on an active live camera stream!
        if !anyContinuousAnimation && !cameraFeedAlive && pendingDraws.isEmpty {
            pauseDisplayLink()
        }
    }
}

// MARK: - UIKit CAMetalLayer Host (Native 3x Retina + Unclipped 8pt Shadow Margin + Zero-Flicker Hysteresis)

private struct LiquidGlassMetalRepresentable: UIViewRepresentable {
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

    func makeUIView(context: Context) -> LiquidGlassHostUIView {
        let view = LiquidGlassHostUIView()
        applyConfig(to: view)
        return view
    }

    func updateUIView(_ uiView: LiquidGlassHostUIView, context: Context) {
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
    /// Extra outer margin (points) around bounds so soft floating ambient drop shadows NEVER clip at CAMetalLayer edge!
    private static let shadowPadPt: CGFloat = 8.0

    private let blurBackdropView = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private let metalLayer = CAMetalLayer()

    private var physicsState = NLGPhysicsStateC()
    private var opticalProfile = NLGOpticalProfileC()
    private var lastBackdropGen: UInt64 = 0
    private var lastRippleRequestID: Int = 0
    private var lastDrawablePixelSize: CGSize = .zero
    private var lastRenderedWindowOrigin: CGPoint = .zero

    private var variant: LiquidGlassOpticalVariant = .regular
    private var tintRGB = SIMD3<Float>(0, 0, 0)
    private var baseTintOpacity: Float = 0.28
    private var borderOpacity: Float = 0.0
    private var shapeKind: LiquidGlassShapeKind = .capsule
    private var backdropMode: LiquidGlassBackdropMode = .automatic
    private var explicitCapsules: [NLGCapsuleDescC]? = nil
    private var metaballSmoothK: Float = 0.0

    private var isRegisteredLiveConsumer: Bool = false
    private var isLockedTierA: Bool = false
    private var isTornDown: Bool = false
    private var needsForceDraw: Bool = true

    var isDrawableReady: Bool {
        !isTornDown && window != nil && !isHidden && alpha > 0.01 && bounds.width > 1 && bounds.height > 1
    }

    var wantsLiveBackdrop: Bool {
        backdropMode != .systemMaterial
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }

    required init?(coder: NSCoder) {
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

        // Native UIVisualEffectView is used STRICTLY when `backdropMode == .systemMaterial` (scrolling lists/sheets).
        // Never toggled dynamically during Tier A/B transitions -> eliminates all blur-pop flickering!
        blurBackdropView.frame = bounds
        blurBackdropView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        blurBackdropView.clipsToBounds = true
        blurBackdropView.isUserInteractionEnabled = false
        blurBackdropView.isHidden = true
        addSubview(blurBackdropView)

        metalLayer.device = LiquidGlassMetalEngine.shared.device ?? UnifiedMetalColorEngine.shared.device ?? MTLCreateSystemDefaultDevice()
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.isOpaque = false
        metalLayer.framebufferOnly = true
        metalLayer.presentsWithTransaction = false
        metalLayer.allowsNextDrawableTimeout = true
        // Native full Retina scale (3.0x on Pro/Retina iPhones!) for diamond-crisp 0.78pt specular lip!
        metalLayer.contentsScale = UIScreen.main.scale
        layer.addSublayer(metalLayer)
    }

    func teardown() {
        isTornDown = true
        LiquidGlassDisplayClock.shared.unregister(self)
        if isRegisteredLiveConsumer {
            isRegisteredLiveConsumer = false
            LiquidGlassMetalEngine.shared.unregisterLiveBackdropConsumer()
        }
    }

    func markNeedsForceDraw() {
        needsForceDraw = true
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard !isTornDown else { return }
        if window != nil {
            syncLiveConsumerRegistration()
            needsForceDraw = true
            LiquidGlassDisplayClock.shared.register(self)
            if bounds.width > 1 && bounds.height > 1 {
                syncMetalLayerGeometryAndDrawImmediately()
            }
        } else {
            LiquidGlassDisplayClock.shared.unregister(self)
            if isRegisteredLiveConsumer {
                isRegisteredLiveConsumer = false
                LiquidGlassMetalEngine.shared.unregisterLiveBackdropConsumer()
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 1, bounds.height > 1 else { return }
        updateSystemMaterialBlurVisibility()
        syncMetalLayerGeometryAndDrawImmediately()
    }

    private func syncMetalLayerGeometryAndDrawImmediately() {
        let pad = Self.shadowPadPt
        let expandedFrame = bounds.insetBy(dx: -pad, dy: -pad)
        let scale = window?.screen.scale ?? UIScreen.main.scale
        let pixelSize = CGSize(
            width: max(2, (expandedFrame.width * scale).rounded()),
            height: max(2, (expandedFrame.height * scale).rounded())
        )
        let sizeChanged = abs(pixelSize.width - lastDrawablePixelSize.width) >= 1.0
            || abs(pixelSize.height - lastDrawablePixelSize.height) >= 1.0

        if metalLayer.frame != expandedFrame || metalLayer.contentsScale != scale || sizeChanged {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            metalLayer.frame = expandedFrame
            metalLayer.contentsScale = scale
            if sizeChanged {
                metalLayer.drawableSize = pixelSize
                lastDrawablePixelSize = pixelSize
            }
            CATransaction.commit()

            // Immediately populate the newly allocated drawable in the SAME layout pass -> ZERO blank flash on resize!
            if sizeChanged && isDrawableReady {
                let engine = LiquidGlassMetalEngine.shared
                let bkgSnap = engine.currentBackdropSnapshot()
                let motion = LiquidGlassMotionBroker.shared.currentSample()
                needsForceDraw = true
                let outcome = prepareFrame(
                    dt: 1.0 / 60.0,
                    motionSample: motion,
                    motionChanged: false,
                    backdrop: bkgSnap,
                    qualityTier: engine.currentQualityTier
                )
                if let item = outcome.drawItem {
                    engine.renderGlass(into: item.drawable, uniforms: item.uniforms, backdrop: bkgSnap)
                }
            }
        }
        LiquidGlassDisplayClock.shared.wake()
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
            updateSystemMaterialBlurVisibility()
            needsForceDraw = true
        }
        if self.backdropMode != backdropMode {
            self.backdropMode = backdropMode
            isLockedTierA = false
            syncLiveConsumerRegistration()
            updateSystemMaterialBlurVisibility()
            needsForceDraw = true
        }
        if self.explicitCapsules != explicitCapsules || abs(self.metaballSmoothK - metaballSmoothK) > 1e-3 {
            self.explicitCapsules = explicitCapsules
            self.metaballSmoothK = metaballSmoothK
            updateSystemMaterialBlurVisibility()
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

    private func syncLiveConsumerRegistration() {
        let wantsLive = (window != nil) && (backdropMode != .systemMaterial)
        if wantsLive && !isRegisteredLiveConsumer {
            isRegisteredLiveConsumer = true
            LiquidGlassMetalEngine.shared.registerLiveBackdropConsumer()
        } else if !wantsLive && isRegisteredLiveConsumer {
            isRegisteredLiveConsumer = false
            LiquidGlassMetalEngine.shared.unregisterLiveBackdropConsumer()
        }
    }

    private func updateSystemMaterialBlurVisibility() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        let useStaticBlur = (backdropMode == .systemMaterial) && (explicitCapsules == nil)
        blurBackdropView.isHidden = !useStaticBlur
        if useStaticBlur {
            blurBackdropView.frame = bounds
            let r = shapeKind.resolvedCornerRadius(for: bounds.size)
            blurBackdropView.layer.cornerRadius = r
            blurBackdropView.layer.cornerCurve = .continuous
        }
    }

    struct FrameOutcome {
        let needsContinuousClock: Bool
        let drawItem: (drawable: CAMetalDrawable, uniforms: NLGFragmentUniformsMetal)?
    }

    func prepareFrame(
        dt: Float,
        motionSample: (gravity: SIMD3<Float>, generation: UInt64),
        motionChanged: Bool,
        backdrop bkgSnap: LiquidGlassMetalEngine.BackdropSnapshot,
        qualityTier: LiquidGlassQualityTier
    ) -> FrameOutcome {
        guard isDrawableReady, let win = window else {
            return FrameOutcome(needsContinuousClock: false, drawItem: nil)
        }

        if motionChanged {
            nlg_update_gyro_gravity(&physicsState, motionSample.gravity.x, motionSample.gravity.y, motionSample.gravity.z, dt)
        }
        let stillAnimating = nlg_step_physics(&physicsState, dt) != 0

        let viewFrameInWindow = convert(bounds, to: win)
        let movedInWindow = abs(viewFrameInWindow.origin.x - lastRenderedWindowOrigin.x) > 0.35
            || abs(viewFrameInWindow.origin.y - lastRenderedWindowOrigin.y) > 0.35

        // Wide hysteresis prevents Tier A <-> Tier B flapping during animations!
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
                if overlapFrac < 0.14 {
                    isLockedTierA = false
                }
            } else {
                if overlapFrac >= 0.32 {
                    isLockedTierA = true
                }
            }
            return isLockedTierA
        }()

        let backdropChanged = canUseTierA && (bkgSnap.generation != lastBackdropGen)
        if backdropChanged {
            lastBackdropGen = bkgSnap.generation
        }

        let needsDrawNow = needsForceDraw || stillAnimating || motionChanged || backdropChanged || movedInWindow
        if !needsDrawNow {
            return FrameOutcome(needsContinuousClock: canUseTierA && bkgSnap.isLiveCamera, drawItem: nil)
        }

        guard let drawable = metalLayer.nextDrawable() else {
            // Keep needsForceDraw true so we retry cleanly on the very next vsync instead of dropping permanently!
            needsForceDraw = true
            return FrameOutcome(needsContinuousClock: true, drawItem: nil)
        }

        needsForceDraw = false
        lastRenderedWindowOrigin = viewFrameInWindow.origin

        let pad = Self.shadowPadPt
        let canvasW = bounds.width + pad * 2.0
        let canvasH = bounds.height + pad * 2.0
        let canvasOriginXInWin = viewFrameInWindow.origin.x - pad
        let canvasOriginYInWin = viewFrameInWindow.origin.y - pad

        var u = NLGFragmentUniformsMetal()
        let qualityHigh: Float = (qualityTier == .high) ? 1.0 : 0.0
        u.viewSizeAndScreen = SIMD4<Float>(
            Float(canvasW),
            Float(canvasH),
            Float(max(1.0, bkgSnap.windowRect.width)),
            Float(max(1.0, bkgSnap.windowRect.height))
        )
        u.windowFrameInBkg = SIMD4<Float>(
            Float(canvasOriginXInWin - bkgSnap.windowRect.origin.x),
            Float(canvasOriginYInWin - bkgSnap.windowRect.origin.y),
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

        let padF = Float(pad)
        let capsulesList: [NLGCapsuleDescC]
        if let explicit = explicitCapsules, !explicit.isEmpty {
            capsulesList = explicit.map { c in
                NLGCapsuleDescC(
                    centerX: c.centerX + padF,
                    centerY: c.centerY + padF,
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
                    centerX: Float(bounds.width * 0.5) + padF,
                    centerY: Float(bounds.height * 0.5) + padF,
                    halfW: Float(max(1.0, bounds.width * 0.5)),
                    halfH: Float(max(1.0, bounds.height * 0.5)),
                    cornerRadius: Float(max(0.0, r)),
                    activeWeight: (variant == .lens) ? 1.0 : 0.0
                )
            ]
        }

        let hasNativeBlurBehind = !blurBackdropView.isHidden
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
            hasNativeBlurBehind ? 1.0 : 0.0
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
            drawItem: (drawable: drawable, uniforms: u)
        )
    }
}
