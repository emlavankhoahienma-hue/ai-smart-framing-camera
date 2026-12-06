//
//  LiquidGlassSurface.swift
//  AISmartFramingCamera
//
//  Unified Liquid Glass Surface & Metaball Container for Align Studio:
//    - iOS 26+: 100% Native Apple Liquid Glass (`.glassEffect`, `GlassEffectContainer`, `.glassEffectID`, `.glassEffectUnion`).
//               Zero emulation code, zero C++/Metal overhead!
//    - iOS 17–18: C++20 Physics + Metal MSL 3.1 Optical Refraction Engine:
//      * Tier A (over Live Camera / Active Photo): Real-time 3D Snell refraction + Cauchy RGB rim dispersion + Dual-Kawase frost
//      * Tier B (over Scrolling Sheets / Chrome): Native UIVisualEffectView base + Metal optical Fresnel/specular/caustic/ripple rim
//      * Shared single-pass smooth-min metaball merging inside `LiquidGlassContainer`
//      * Auto-sleeping CADisplayLink + background Metal safety + Reduce Transparency / Low Power Mode compliance
//

import SwiftUI
import UIKit
import Metal
import QuartzCore
import simd

// MARK: - Public Configuration Types

public enum LiquidGlassBackdropMode: Sendable, Equatable {
    case automatic      // Tier A live backdrop whenever intersecting camera/photo viewport, Tier B otherwise
    case liveBackdrop   // Prefer live camera/photo GPU refraction
    case systemMaterial // Native UIVisualEffectView blur + Metal optical meniscus overlay (best for scrolling lists)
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
        tintOpacity: Double = 0.44,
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
        tintOpacity: Double = 0.52,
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
        let tintedGlass: Glass = tintOpacity > 0.01 ? baseGlass.tint(tint.opacity(min(0.76, tintOpacity))) : baseGlass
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
                // Report geometry up to parent `LiquidGlassContainer` so all sibling pills merge smoothly as 1 metaball pass!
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
        switch shapeKind {
        case .capsule:
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay(Capsule().fill(tint.opacity(tintOpacity)))
        case .circle:
            Circle()
                .fill(.ultraThinMaterial)
                .overlay(Circle().fill(tint.opacity(tintOpacity)))
        case .roundedRect(let r):
            let s = RoundedRectangle(cornerRadius: r, style: .continuous)
            s.fill(.ultraThinMaterial)
                .overlay(s.fill(tint.opacity(tintOpacity)))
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
            let tinted: Glass = tintOpacity > 0.01 ? baseGlass.tint(tint.opacity(min(0.76, tintOpacity))) : baseGlass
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
                x: (interactive && isPressed) ? 1.038 + abs(dragNormalized.width) * 0.025 : 1.0,
                y: (interactive && isPressed) ? 1.038 - abs(dragNormalized.width) * 0.014 : 1.0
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
        tintOpacity: Double = 0.44,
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

// MARK: - UIKit CAMetalLayer + Self-Sleeping CADisplayLink Host (iOS 17–18 Optical Engine)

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
    private let blurBackdropView = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private let metalLayer = CAMetalLayer()

    private var displayLink: CADisplayLink?
    private var physicsState = NLGPhysicsStateC()
    private var opticalProfile = NLGOpticalProfileC()
    private var lastTickTimestamp: CFTimeInterval = 0
    private var lastBackdropGen: UInt64 = 0
    private var lastMotionGen: UInt64 = 0
    private var lastRippleRequestID: Int = 0

    private var variant: LiquidGlassOpticalVariant = .regular
    private var tintRGB = SIMD3<Float>(0, 0, 0)
    private var baseTintOpacity: Float = 0.44
    private var borderOpacity: Float = 0.0
    private var shapeKind: LiquidGlassShapeKind = .capsule
    private var backdropMode: LiquidGlassBackdropMode = .automatic
    private var explicitCapsules: [NLGCapsuleDescC]? = nil
    private var metaballSmoothK: Float = 0.0

    private var isRegisteredLiveConsumer: Bool = false
    private var isRegisteredMotion: Bool = false
    private var isAppActive: Bool = true
    private var isTornDown: Bool = false
    private var needsForceDraw: Bool = true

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

        // Tier-B base blur (hidden automatically when Tier-A live GPU backdrop covers this view)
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
        metalLayer.contentsScale = min(UIScreen.main.scale, 2.0)
        layer.addSublayer(metalLayer)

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

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func teardown() {
        isTornDown = true
        displayLink?.invalidate()
        displayLink = nil
        if isRegisteredLiveConsumer {
            isRegisteredLiveConsumer = false
            LiquidGlassMetalEngine.shared.unregisterLiveBackdropConsumer()
        }
        if isRegisteredMotion {
            isRegisteredMotion = false
            LiquidGlassMotionBroker.shared.unregisterSurface()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard !isTornDown else { return }
        if window != nil {
            if !isRegisteredMotion {
                isRegisteredMotion = true
                LiquidGlassMotionBroker.shared.registerSurface()
            }
            syncLiveConsumerRegistration()
            ensureDisplayLink()
            wakeDisplayLink()
        } else {
            displayLink?.isPaused = true
            if isRegisteredLiveConsumer {
                isRegisteredLiveConsumer = false
                LiquidGlassMetalEngine.shared.unregisterLiveBackdropConsumer()
            }
            if isRegisteredMotion {
                isRegisteredMotion = false
                LiquidGlassMotionBroker.shared.unregisterSurface()
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 1, bounds.height > 1 else { return }
        let scale = min(window?.screen.scale ?? UIScreen.main.scale, 2.0)
        if metalLayer.frame != bounds || metalLayer.contentsScale != scale {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            metalLayer.frame = bounds
            metalLayer.contentsScale = scale
            metalLayer.drawableSize = CGSize(
                width: max(2, (bounds.width * scale).rounded()),
                height: max(2, (bounds.height * scale).rounded())
            )
            CATransaction.commit()
        }
        updateTierBBlurClip()
        wakeDisplayLink()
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
            updateTierBBlurClip()
            needsForceDraw = true
        }
        if self.backdropMode != backdropMode {
            self.backdropMode = backdropMode
            syncLiveConsumerRegistration()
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
            nlg_trigger_ripple(&physicsState, Float(rippleOrigin.x), Float(rippleOrigin.y), 0.90)
            needsForceDraw = true
        }
        if physicsState.needsRedraw != 0 || needsForceDraw {
            wakeDisplayLink()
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

    private func updateTierBBlurClip() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        blurBackdropView.frame = bounds
        if explicitCapsules != nil {
            // Multi-capsule metaball container handles its own exact SDF silhouette without rectangular UIBlurEffect box
            blurBackdropView.isHidden = true
            return
        }
        let r = shapeKind.resolvedCornerRadius(for: bounds.size)
        blurBackdropView.layer.cornerRadius = r
        blurBackdropView.layer.cornerCurve = .continuous
    }

    private func ensureDisplayLink() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(handleDisplayTick(_:)))
        let tier = LiquidGlassMetalEngine.shared.currentQualityTier
        let prefFPS: Float = (tier == .high) ? 60 : 30
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: prefFPS, preferred: prefFPS)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func wakeDisplayLink() {
        guard !isTornDown, isAppActive, window != nil else { return }
        needsForceDraw = true
        ensureDisplayLink()
        displayLink?.isPaused = false
    }

    @objc private func handleWillResignActive() {
        isAppActive = false
        displayLink?.isPaused = true
    }

    @objc private func handleDidBecomeActive() {
        isAppActive = true
        if window != nil {
            wakeDisplayLink()
        }
    }

    @objc private func handleStaticBackdropUpdated() {
        if window != nil && isAppActive {
            wakeDisplayLink()
        }
    }

    @objc private func handleDisplayTick(_ link: CADisplayLink) {
        guard !isTornDown, isAppActive, let win = window, bounds.width > 1, bounds.height > 1 else {
            link.isPaused = true
            return
        }

        let dt: Float
        if lastTickTimestamp > 0 {
            dt = Float(max(1.0 / 240.0, min(1.0 / 15.0, link.timestamp - lastTickTimestamp)))
        } else {
            dt = 1.0 / 60.0
        }
        lastTickTimestamp = link.timestamp

        // 1. Poll shared CoreMotion gravity (gyro-driven specular light glide)
        let motionSample = LiquidGlassMotionBroker.shared.currentSample()
        let motionChanged = (motionSample.generation != lastMotionGen)
        if motionChanged {
            lastMotionGen = motionSample.generation
            nlg_update_gyro_gravity(&physicsState, motionSample.gravity.x, motionSample.gravity.y, motionSample.gravity.z, dt)
        }

        // 2. Step C++20 springs + 2D capillary ripples
        let stillAnimating = nlg_step_physics(&physicsState, dt) != 0

        // 3. Refresh shared live camera backdrop if this surface can use Tier A
        let engine = LiquidGlassMetalEngine.shared
        if backdropMode != .systemMaterial {
            engine.refreshCameraBackdropIfNeeded()
        }
        let bkgSnap = engine.currentBackdropSnapshot()

        // Determine if view substantially overlaps the live GPU backdrop rect (Tier A) vs system chrome (Tier B)
        let viewFrameInWindow = convert(bounds, to: win)
        let canUseTierA: Bool = {
            guard backdropMode != .systemMaterial,
                  bkgSnap.sharpTex != nil,
                  bkgSnap.windowRect.width > 32,
                  bkgSnap.windowRect.height > 32 else {
                return false
            }
            let inter = viewFrameInWindow.intersection(bkgSnap.windowRect)
            let viewArea = max(1.0, viewFrameInWindow.width * viewFrameInWindow.height)
            let overlapFrac = (inter.isNull ? 0.0 : (inter.width * inter.height)) / viewArea
            return overlapFrac >= 0.40
        }()

        // Sync Tier-B native UIVisualEffectView visibility cleanly
        let shouldShowTierBBlur = !canUseTierA && (explicitCapsules == nil)
        if blurBackdropView.isHidden != !shouldShowTierBBlur {
            blurBackdropView.isHidden = !shouldShowTierBBlur
        }

        let backdropChanged = canUseTierA && (bkgSnap.generation != lastBackdropGen)
        if backdropChanged {
            lastBackdropGen = bkgSnap.generation
        }

        // Skip redundant GPU draw when idle!
        if !needsForceDraw && !stillAnimating && !motionChanged && !backdropChanged {
            // Pause CADisplayLink completely (0% idle GPU!) when not over a live streaming camera feed
            if !(canUseTierA && bkgSnap.isLiveCamera) {
                link.isPaused = true
                lastTickTimestamp = 0
            }
            return
        }
        needsForceDraw = false

        guard let drawable = metalLayer.nextDrawable() else { return }

        // Pack 16-byte aligned uniforms mirroring `NLGFragmentUniforms`
        var u = NLGFragmentUniformsMetal()
        let qualityHigh: Float = (engine.currentQualityTier == .high) ? 1.0 : 0.0
        u.viewSizeAndScreen = SIMD4<Float>(
            Float(bounds.width),
            Float(bounds.height),
            Float(max(1.0, bkgSnap.windowRect.width)),
            Float(max(1.0, bkgSnap.windowRect.height))
        )
        u.windowFrameInBkg = SIMD4<Float>(
            Float(viewFrameInWindow.origin.x - bkgSnap.windowRect.origin.x),
            Float(viewFrameInWindow.origin.y - bkgSnap.windowRect.origin.y),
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
        let effTintAlpha: Float = (variant == .regular) ? baseTintOpacity : min(baseTintOpacity, 0.22)
        u.tintRGBA = SIMD4<Float>(tintRGB.x, tintRGB.y, tintRGB.z, effTintAlpha)
        u.lightAndPress = SIMD4<Float>(
            physicsState.lightX,
            physicsState.lightY,
            physicsState.lightZ,
            physicsState.pressSpringPos
        )

        let capsulesList: [NLGCapsuleDescC]
        if let explicit = explicitCapsules, !explicit.isEmpty {
            capsulesList = explicit
        } else {
            let r = shapeKind.resolvedCornerRadius(for: bounds.size)
            // Inset by 0.6pt so anti-aliased edge never clips against CAMetalLayer bounds
            capsulesList = [
                NLGCapsuleDescC(
                    centerX: Float(bounds.width * 0.5),
                    centerY: Float(bounds.height * 0.5),
                    halfW: Float(max(1.0, bounds.width * 0.5 - 0.6)),
                    halfH: Float(max(1.0, bounds.height * 0.5 - 0.6)),
                    cornerRadius: Float(max(0.0, r - 0.5)),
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
            shouldShowTierBBlur ? 1.0 : 0.0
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

        engine.renderGlass(into: drawable, uniforms: u, backdrop: bkgSnap)
    }
}
