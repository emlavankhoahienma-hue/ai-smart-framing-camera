//
//  NativeLiquidGlassBridge.swift
//  AISmartFramingCamera
//
//  Zero-bridging-header C-ABI Swift bindings for NativeLiquidGlassCore.cpp +
//  lightweight thermal-guarded CoreMotion gravity broker & iOS 17–18 runtime gate.
//  On iOS 26+, emulation is bypassed 100% natively (zero CMMotionManager, zero C++/Metal work).
//

import Foundation
import CoreGraphics
import simd
#if canImport(UIKit)
import UIKit
#endif
#if canImport(CoreMotion)
import CoreMotion
#endif

// MARK: - C-ABI Layout-Exact Structs (Matching NativeLiquidGlassCore.h)

public enum LiquidGlassOpticalVariant: Int32, Sendable, Equatable {
    case regular = 0 // Balanced frosted HUD pills & toolbars
    case clear   = 1 // Crystal-clear liquid glass with vivid Snell/Cauchy rim
    case lens    = 2 // Active magnifying liquid droplet / interactive loupe
}

@frozen
public struct NLGCapsuleDescC: Sendable, Equatable {
    public var centerX: Float
    public var centerY: Float
    public var halfW: Float
    public var halfH: Float
    public var cornerRadius: Float
    public var activeWeight: Float
    public var pad0: Float
    public var pad1: Float

    public init(
        centerX: Float = 0,
        centerY: Float = 0,
        halfW: Float = 22,
        halfH: Float = 22,
        cornerRadius: Float = 22,
        activeWeight: Float = 0
    ) {
        self.centerX = centerX
        self.centerY = centerY
        self.halfW = halfW
        self.halfH = halfH
        self.cornerRadius = cornerRadius
        self.activeWeight = activeWeight
        self.pad0 = 0
        self.pad1 = 0
    }
}

@frozen
public struct NLGRipplePacketC: Sendable, Equatable {
    public var originX: Float
    public var originY: Float
    public var ageSec: Float
    public var amplitude: Float
    public var speedPtPerSec: Float
    public var waveK: Float
    public var decayAlpha: Float
    public var ringBeta: Float

    public static let inactive = NLGRipplePacketC(
        originX: 0, originY: 0, ageSec: -1, amplitude: 0,
        speedPtPerSec: 148, waveK: 0.34, decayAlpha: 5.4, ringBeta: 0.0042
    )
}

@frozen
public struct NLGPhysicsStateC: Sendable {
    public var pressSpringPos: Float = 0
    public var pressSpringVel: Float = 0
    public var pressTarget: Float = 0
    public var stretchXPos: Float = 0
    public var stretchXVel: Float = 0
    public var stretchYPos: Float = 0
    public var stretchYVel: Float = 0
    public var dragTargetX: Float = 0
    public var dragTargetY: Float = 0

    public var lightX: Float = -0.46
    public var lightY: Float = -0.62
    public var lightZ: Float = 0.635
    public var smoothedGravityX: Float = 0
    public var smoothedGravityY: Float = -0.78
    public var smoothedGravityZ: Float = -0.62
    public var gyroMotionEnergy: Float = 0

    public var backdropLumaEMA: Float = 0.32
    public var adaptiveTintOpacity: Float = 0.42

    public var ripples: (NLGRipplePacketC, NLGRipplePacketC, NLGRipplePacketC, NLGRipplePacketC) = (
        .inactive, .inactive, .inactive, .inactive
    )
    public var activeRippleCount: Int32 = 0
    public var nextRippleSlot: UInt32 = 0

    public var variant: Int32 = 0
    public var needsRedraw: Int32 = 0

    public init() {}
}

@frozen
public struct NLGOpticalProfileC: Sendable, Equatable {
    public var ior: Float = 1.45
    public var dispersion: Float = 0.024
    public var roughness: Float = 0.38
    public var bevelWidthPt: Float = 11.5
    public var thicknessPt: Float = 16.0
    public var magnify: Float = 1.03
    public var specularBoost: Float = 0.92
    public var causticBoost: Float = 0.38

    public init() {}
}

@frozen
public struct NLGOpticalSampleC: Sendable, Equatable {
    public var sdf: Float = 0
    public var height01: Float = 0
    public var nx: Float = 0
    public var ny: Float = 0
    public var nz: Float = 1
    public var refractUVDeltaRX: Float = 0
    public var refractUVDeltaRY: Float = 0
    public var refractUVDeltaGX: Float = 0
    public var refractUVDeltaGY: Float = 0
    public var refractUVDeltaBX: Float = 0
    public var refractUVDeltaBY: Float = 0
    public var fresnel: Float = 0
    public var specular: Float = 0
    public var caustic: Float = 0
    public var rimFactor: Float = 0

    public init() {}
}

// MARK: - @_silgen_name Declarations (NativeLiquidGlassCore.cpp)

@_silgen_name("nlg_get_optical_profile")
public func nlg_get_optical_profile(
    _ variant: Int32,
    _ outProfile: UnsafeMutablePointer<NLGOpticalProfileC>
)

@_silgen_name("nlg_state_init")
public func nlg_state_init(
    _ state: UnsafeMutablePointer<NLGPhysicsStateC>,
    _ variant: Int32
)

@_silgen_name("nlg_trigger_ripple")
public func nlg_trigger_ripple(
    _ state: UnsafeMutablePointer<NLGPhysicsStateC>,
    _ originX: Float,
    _ originY: Float,
    _ amplitude: Float
)

@_silgen_name("nlg_set_interaction")
public func nlg_set_interaction(
    _ state: UnsafeMutablePointer<NLGPhysicsStateC>,
    _ isPressed: Int32,
    _ dragOffsetX: Float,
    _ dragOffsetY: Float
)

@_silgen_name("nlg_update_gyro_gravity")
public func nlg_update_gyro_gravity(
    _ state: UnsafeMutablePointer<NLGPhysicsStateC>,
    _ gx: Float,
    _ gy: Float,
    _ gz: Float,
    _ dtSec: Float
)

@_silgen_name("nlg_update_backdrop_luma")
public func nlg_update_backdrop_luma(
    _ state: UnsafeMutablePointer<NLGPhysicsStateC>,
    _ measuredLuma01: Float,
    _ baseTintOpacity: Float,
    _ dtSec: Float
)

@_silgen_name("nlg_step_physics")
public func nlg_step_physics(
    _ state: UnsafeMutablePointer<NLGPhysicsStateC>,
    _ dtSec: Float
) -> Int32

@_silgen_name("nlg_evaluate_optics")
public func nlg_evaluate_optics(
    _ state: UnsafePointer<NLGPhysicsStateC>,
    _ capsules: UnsafePointer<NLGCapsuleDescC>,
    _ capsuleCount: Int32,
    _ metaballSmoothK: Float,
    _ px: Float,
    _ py: Float,
    _ viewportW: Float,
    _ viewportH: Float,
    _ variant: Int32,
    _ outSample: UnsafeMutablePointer<NLGOpticalSampleC>
)

@_silgen_name("nlg_compute_mean_luma_bgra")
public func nlg_compute_mean_luma_bgra(
    _ bgra: UnsafePointer<UInt8>,
    _ width: Int32,
    _ height: Int32,
    _ stride: Int32,
    _ x0: Int32,
    _ y0: Int32,
    _ x1: Int32,
    _ y1: Int32
) -> Float

// MARK: - Runtime Capability & User Preference Gate

public enum LiquidGlassRuntime {
    public static let settingsStorageKey = "align_liquid_glass_ios17_enabled"
    public static let settingsDidChangeNotification = Notification.Name("AlignLiquidGlassPreferenceDidChange")

    /// True ONLY on iOS 26+ when compiled with Xcode 26+ SDK (uses 100% native Apple `.glassEffect`).
    public static var usesNativeIOS26LiquidGlass: Bool {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            return true
        }
        #endif
        return false
    }

    /// User preference for the iOS 17–18 C++20 + Metal Liquid Glass engine (defaults to `true`).
    public static var isIOS17EmulationPreferenceEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: settingsStorageKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: settingsStorageKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: settingsStorageKey)
            NotificationCenter.default.post(name: settingsDidChangeNotification, object: nil)
        }
    }

    /// True when the C++20 + Metal Liquid Glass engine should run (strictly iOS 17–18 + user enabled + accessibility/power OK).
    public static var shouldRunOpticalEngine: Bool {
        guard !usesNativeIOS26LiquidGlass else { return false }
        guard isIOS17EmulationPreferenceEnabled else { return false }
        #if canImport(UIKit)
        if UIAccessibility.isReduceTransparencyEnabled { return false }
        #endif
        let proc = ProcessInfo.processInfo
        if proc.isLowPowerModeEnabled { return false }
        if proc.thermalState == .serious || proc.thermalState == .critical { return false }
        return true
    }

    public static var isReduceMotionEnabled: Bool {
        #if canImport(UIKit)
        return UIAccessibility.isReduceMotionEnabled
        #else
        return false
        #endif
    }
}

// MARK: - Lightweight Ref-Counted Gravity Broker (iOS 17–18 Specular Tilt Only; Zero Overhead on iOS 26+)

public final class LiquidGlassMotionBroker: @unchecked Sendable {
    public static let shared = LiquidGlassMotionBroker()

    private let lock = NSLock()
    private var subscriberCount: Int = 0
    private var latestGravity = SIMD3<Float>(0, -0.78, -0.62)
    private var sampleGeneration: UInt64 = 0

    #if canImport(CoreMotion) && os(iOS)
    private let motionManager = CMMotionManager()
    private let motionQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.alignai.liquidglass.motion"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .utility
        return q
    }()
    #endif

    private init() {}

    public func registerSurface() {
        guard !LiquidGlassRuntime.usesNativeIOS26LiquidGlass else { return }
        lock.lock()
        subscriberCount += 1
        let shouldStart = (subscriberCount == 1)
        lock.unlock()
        if shouldStart {
            startIfAllowed()
        }
    }

    public func unregisterSurface() {
        guard !LiquidGlassRuntime.usesNativeIOS26LiquidGlass else { return }
        lock.lock()
        subscriberCount = max(0, subscriberCount - 1)
        let shouldStop = (subscriberCount == 0)
        lock.unlock()
        if shouldStop {
            stopMotion()
        }
    }

    public func currentSample() -> (gravity: SIMD3<Float>, generation: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        return (latestGravity, sampleGeneration)
    }

    private func startIfAllowed() {
        #if canImport(CoreMotion) && os(iOS)
        guard LiquidGlassRuntime.shouldRunOpticalEngine,
              !LiquidGlassRuntime.isReduceMotionEnabled,
              motionManager.isDeviceMotionAvailable,
              !motionManager.isDeviceMotionActive else {
            return
        }
        motionManager.deviceMotionUpdateInterval = 1.0 / 25.0
        motionManager.startDeviceMotionUpdates(to: motionQueue) { [weak self] motion, _ in
            guard let self, let motion else { return }
            let g = SIMD3<Float>(
                Float(motion.gravity.x),
                Float(motion.gravity.y),
                Float(motion.gravity.z)
            )
            self.lock.lock()
            let diff = abs(g.x - self.latestGravity.x) + abs(g.y - self.latestGravity.y) + abs(g.z - self.latestGravity.z)
            if diff > 0.004 {
                self.latestGravity = g
                self.sampleGeneration &+= 1
            }
            self.lock.unlock()
        }
        #endif
    }

    private func stopMotion() {
        #if canImport(CoreMotion) && os(iOS)
        if motionManager.isDeviceMotionActive {
            motionManager.stopDeviceMotionUpdates()
        }
        #endif
    }
}
