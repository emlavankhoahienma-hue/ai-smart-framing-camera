//
//  NativeLiquidGlassBridge.swift
//  AISmartFramingCamera
//
//  Zero-bridging-header C-ABI Swift bindings for NativeLiquidGlassCore.cpp +
//  Single Source of Truth `LiquidGlassSpec` / `LiquidGlassRole` +
//  Reactive `LiquidGlassEnvironmentObserver` (thermal, Low Power, Reduce Transparency/Motion) +
//  Lightweight Debug Lifecycle Telemetry (`LiquidGlassDiagnostics`, default OFF, persisted prev/curr session logs) +
//  Ref-Counted CoreMotion Gravity Broker (0% overhead on iOS 26+).
//

import Foundation
import CoreGraphics
import simd
import Darwin
#if canImport(SwiftUI)
import SwiftUI
#endif
#if canImport(UIKit)
import UIKit
#endif
#if canImport(CoreMotion)
import CoreMotion
#endif

// MARK: - C-ABI Layout-Exact Structs (Matching NativeLiquidGlassCore.h)

public enum LiquidGlassOpticalVariant: Int32, Sendable, Equatable {
    case regular = 0 // Balanced smoked translucent glass (HUD capsules, toolbars, floating orbs)
    case clear   = 1 // Crystal-clear liquid glass with vivid Snell/Cauchy rim (zoom pill, timer)
    case lens    = 2 // Active magnifying liquid droplet / sliding tab & zoom loupe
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
        speedPtPerSec: 156, waveK: 0.36, decayAlpha: 5.6, ringBeta: 0.0044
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
    public var adaptiveTintOpacity: Float = 0.24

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
    public var ior: Float = 1.48
    public var dispersion: Float = 0.034
    public var roughness: Float = 0.22
    public var bevelWidthPt: Float = 13.0
    public var thicknessPt: Float = 24.0
    public var magnify: Float = 1.035
    public var specularBoost: Float = 0.92
    public var causticBoost: Float = 0.42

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

// MARK: - Single Source of Truth: Unified Liquid Glass Design System Tokens

public enum LiquidGlassRole: String, Sendable, Equatable {
    case floatingLiveCapsule // Zoom pill (.5/1x/2/3), countdown orb, AI drag dock over live camera
    case floatingHudCapsule  // TopCameraBar pills, VU meter, Horizon Lock, Video timer, QR pill, Pro HUD
    case floatingActionOrb   // Camera flip, AI viewfinder, Film drawer badge, empty gallery tile
    case modeSwitcherTrack   // ẢNH / PRO / VIDEO outer floating pill
    case slidingLensDroplet  // Active crystal lens droplet gliding over selected tab/zoom
    case sheetOverlay        // Floating pill over scrolling list/sheet (Gallery, Settings)
}

public struct LiquidGlassSpec: Sendable, Equatable {
    public let role: LiquidGlassRole
    public let variant: LiquidGlassOpticalVariant
    public let liveTintOpacity: Double
    public let darkChromeElevation: Float // Smooth calibrated brightness over pure #000000 OLED black
    public let interactive: Bool

    public static func spec(for role: LiquidGlassRole) -> LiquidGlassSpec {
        switch role {
        case .floatingLiveCapsule:
            return LiquidGlassSpec(role: role, variant: .clear, liveTintOpacity: 0.16, darkChromeElevation: 1.00, interactive: true)
        case .floatingHudCapsule:
            return LiquidGlassSpec(role: role, variant: .regular, liveTintOpacity: 0.24, darkChromeElevation: 0.96, interactive: false)
        case .floatingActionOrb:
            return LiquidGlassSpec(role: role, variant: .regular, liveTintOpacity: 0.22, darkChromeElevation: 1.04, interactive: true)
        case .modeSwitcherTrack:
            return LiquidGlassSpec(role: role, variant: .regular, liveTintOpacity: 0.20, darkChromeElevation: 1.02, interactive: false)
        case .slidingLensDroplet:
            return LiquidGlassSpec(role: role, variant: .lens, liveTintOpacity: 0.12, darkChromeElevation: 1.15, interactive: true)
        case .sheetOverlay:
            return LiquidGlassSpec(role: role, variant: .regular, liveTintOpacity: 0.30, darkChromeElevation: 0.92, interactive: false)
        }
    }
}

// MARK: - Render Mode, Fallback Reasons & Reactive Environment Observer

public enum LiquidGlassFallbackReason: String, Sendable, Equatable {
    case none = "none"
    case userDisabled = "user_disabled"
    case reduceTransparency = "reduce_transparency"
    case lowPowerMode = "low_power_mode"
    case thermalSerious = "thermal_serious"
    case thermalCritical = "thermal_critical"
    case metalUnavailable = "metal_unavailable"

    public var displayTextVN: String {
        switch self {
        case .none: return "Đang chạy quang học thật"
        case .userDisabled: return "Người dùng tắt trong Cài đặt"
        case .reduceTransparency: return "Trợ năng: Giảm trong suốt"
        case .lowPowerMode: return "Chế độ Nguồn điện thấp"
        case .thermalSerious: return "Nhiệt độ máy cao (Serious)"
        case .thermalCritical: return "Nhiệt độ máy quá cao (Critical)"
        case .metalUnavailable: return "Metal pipeline không sẵn sàng"
        }
    }
}

public enum LiquidGlassEffectiveTier: String, Sendable, Equatable {
    case nativeIOS26 = "native_ios26"
    case opticalHigh = "optical_high_60hz"
    case opticalBalanced = "optical_balanced_30hz"
    case fallback = "fallback_minimal"

    public var isOpticalActive: Bool {
        self == .opticalHigh || self == .opticalBalanced
    }
}

public enum LiquidGlassRuntime {
    public static let settingsStorageKey = "align_liquid_glass_ios17_enabled"
    public static let settingsDidChangeNotification = Notification.Name("AlignLiquidGlassPreferenceDidChange")

    /// True ONLY on iOS 26+ when compiled with Xcode 26+ SDK (uses 100% native Apple `.glassEffect`).
    public static var usesNativeIOS26LiquidGlass: Bool {
        #if os(iOS) && compiler(>=6.2)
        if #available(iOS 26.0, *) {
            return true
        }
        #endif
        return false
    }

    public static let isHighPerfHardware: Bool = {
        let memGB = Double(ProcessInfo.processInfo.physicalMemory) / (1024.0 * 1024.0 * 1024.0)
        return memGB >= 5.2 // 6GB+ (iPhone 12 Pro / 13 Pro / 14 / 15 / 16 / 17+)
    }()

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

    /// Pure, deterministic environment policy (unit-tested in CI across all thermal/power/accessibility states).
    /// NOTE: Because Liquid Glass on iOS 17–18 is scoped to the lightweight zero-idle-cost SwiftUI `.layerEffect`
    /// (`ẢNH | PRO | VIDEO` droplet, 0 IOSurface, 0 CAMetalLayer, 0% GPU at rest), `.serious` thermal state and
    /// Low Power Mode step down to `.opticalBalanced` (pausing any heavy live-backdrop ingest) rather than killing
    /// the glass droplet into `fallback_minimal`. Only `.critical` thermal, Reduce Transparency, or explicit user
    /// disable drops to `.fallback`.
    public static func evaluateEnvironment(
        isNativeIOS26: Bool,
        userEnabled: Bool,
        reduceTransparency: Bool,
        isLowPowerMode: Bool,
        thermalState: ProcessInfo.ThermalState,
        isHighPerfHardware: Bool
    ) -> (tier: LiquidGlassEffectiveTier, reason: LiquidGlassFallbackReason) {
        if isNativeIOS26 {
            return (.nativeIOS26, .none)
        }
        if !userEnabled {
            return (.fallback, .userDisabled)
        }
        if reduceTransparency {
            return (.fallback, .reduceTransparency)
        }
        if thermalState == .critical {
            return (.fallback, .thermalCritical)
        }
        if isLowPowerMode || thermalState == .serious || thermalState == .fair {
            return (.opticalBalanced, .none)
        }
        return (isHighPerfHardware ? .opticalHigh : .opticalBalanced, .none)
    }

    public static func evaluateEnvironment() -> (tier: LiquidGlassEffectiveTier, reason: LiquidGlassFallbackReason) {
        let proc = ProcessInfo.processInfo
        #if canImport(UIKit)
        let reduceTrans = UIAccessibility.isReduceTransparencyEnabled
        #else
        let reduceTrans = false
        #endif
        return evaluateEnvironment(
            isNativeIOS26: usesNativeIOS26LiquidGlass,
            userEnabled: isIOS17EmulationPreferenceEnabled,
            reduceTransparency: reduceTrans,
            isLowPowerMode: proc.isLowPowerModeEnabled,
            thermalState: proc.thermalState,
            isHighPerfHardware: isHighPerfHardware
        )
    }

    /// True only when heavy live-camera Kawase backdrop blur is permitted (paused under Low Power Mode or `.serious`/`.critical` thermals
    /// while the lightweight zero-idle-cost `ẢNH | PRO | VIDEO` SwiftUI `.layerEffect` droplet stays active!).
    public static var shouldRunHeavyLiveBackdrop: Bool {
        let env = evaluateEnvironment()
        guard env.tier.isOpticalActive else { return false }
        let proc = ProcessInfo.processInfo
        if proc.isLowPowerModeEnabled { return false }
        switch proc.thermalState {
        case .nominal, .fair:
            return true
        case .serious, .critical:
            return false
        @unknown default:
            return false
        }
    }

    /// Honest live thermal/power summary displayed in Liquid Glass Diagnostics.
    public static var environmentThermalPowerSummaryVN: String {
        let proc = ProcessInfo.processInfo
        var parts: [String] = []
        switch proc.thermalState {
        case .nominal: parts.append("Nhiệt: Nominal")
        case .fair: parts.append("Nhiệt: Fair")
        case .serious: parts.append("Nhiệt: Serious (chế độ nhẹ)")
        case .critical: parts.append("Nhiệt: Critical (tạm nghỉ)")
        @unknown default: parts.append("Nhiệt: Khác")
        }
        if proc.isLowPowerModeEnabled {
            parts.append("Nguồn thấp")
        }
        return parts.joined(separator: " · ")
    }

    /// True when the C++20 + Metal Liquid Glass engine should run (strictly iOS 17–18 + power/thermal/accessibility OK).
    public static var shouldRunOpticalEngine: Bool {
        evaluateEnvironment().tier.isOpticalActive
    }

    public static var isReduceMotionEnabled: Bool {
        #if canImport(UIKit)
        return UIAccessibility.isReduceMotionEnabled
        #else
        return false
        #endif
    }
}

#if canImport(SwiftUI)
/// Single reactive observer so EVERY glass element degrades & recovers atomically together
/// (eliminates progressive per-view drop-off when thermalState or Low Power changes!).
@MainActor
public final class LiquidGlassEnvironmentObserver: ObservableObject {
    public static let shared = LiquidGlassEnvironmentObserver()

    @Published public private(set) var effectiveTier: LiquidGlassEffectiveTier
    @Published public private(set) var fallbackReason: LiquidGlassFallbackReason
    @Published public private(set) var isReduceMotionEnabled: Bool

    private init() {
        let initial = LiquidGlassRuntime.evaluateEnvironment()
        self.effectiveTier = initial.tier
        self.fallbackReason = initial.reason
        self.isReduceMotionEnabled = LiquidGlassRuntime.isReduceMotionEnabled
        subscribeToSystemNotifications()
    }

    public var isOpticalActive: Bool {
        effectiveTier.isOpticalActive
    }

    private func subscribeToSystemNotifications() {
        let nc = NotificationCenter.default
        let names: [Notification.Name] = [
            ProcessInfo.thermalStateDidChangeNotification,
            Notification.Name.NSProcessInfoPowerStateDidChange,
            LiquidGlassRuntime.settingsDidChangeNotification
        ]
        for name in names {
            nc.addObserver(self, selector: #selector(handleEnvironmentChanged), name: name, object: nil)
        }
        #if canImport(UIKit)
        nc.addObserver(
            self, selector: #selector(handleEnvironmentChanged),
            name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil
        )
        nc.addObserver(
            self, selector: #selector(handleEnvironmentChanged),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil
        )
        #endif
    }

    @objc nonisolated private func handleEnvironmentChanged() {
        Task { @MainActor [weak self] in
            self?.refreshNow()
        }
    }

    public func refreshNow() {
        let next = LiquidGlassRuntime.evaluateEnvironment()
        let nextReduceMotion = LiquidGlassRuntime.isReduceMotionEnabled
        let prevTier = effectiveTier
        let prevReason = fallbackReason

        if next.tier != effectiveTier { effectiveTier = next.tier }
        if next.reason != fallbackReason { fallbackReason = next.reason }
        if nextReduceMotion != isReduceMotionEnabled { isReduceMotionEnabled = nextReduceMotion }

        if prevTier != next.tier || prevReason != next.reason {
            LiquidGlassDiagnostics.shared.record(
                event: "ENV_TIER_CHANGE",
                elementID: "global",
                detail: "from=\(prevTier.rawValue)(\(prevReason.rawValue)) to=\(next.tier.rawValue)(\(next.reason.rawValue)) reduceMotion=\(nextReduceMotion)"
            )
        }
    }
}
#endif

// MARK: - Lightweight Lifecycle & Resource Diagnostics (Default OFF — 0% Overhead When Disabled)

public struct LiquidGlassResourceSnapshot: Sendable, Equatable {
    public var liveHostViews: Int = 0
    public var liveIOSurfaces: Int = 0
    public var liveIOSurfaceBytes: Int = 0
    public var liveBackdropTextures: Int = 0
    public var liveBackdropBytes: Int = 0
    public var totalSurfacesCreated: Int = 0
    public var totalSurfacesDestroyed: Int = 0
    public var cameraEnterCount: Int = 0
    public var backgroundCount: Int = 0
    public var foregroundCount: Int = 0
    public var failedCommandBuffers: Int = 0
    public var totalLiveFramesRendered: Int = 0
    public var lastBatchRenderMs: Double = 0
    public var lastBackdropIngestMs: Double = 0
    public var residentMemoryMB: Double = 0
    public var currentBackdropOwner: String = "none"
    public var currentTier: String = "unknown"
    public var fallbackReason: String = "none"

    public init() {}
}

public final class LiquidGlassDiagnostics: @unchecked Sendable {
    public static let shared = LiquidGlassDiagnostics()
    public static let enabledStorageKey = "align_liquid_glass_debug_diag_enabled"
    public static let diagnosticsDidUpdateNotification = Notification.Name("AlignLiquidGlassDiagnosticsDidUpdate")

    private let lock = NSLock()
    private var _isEnabled: Bool
    private var snapshot = LiquidGlassResourceSnapshot()
    private var ringLines: [String] = []
    private let maxRingLines: Int = 600
    private let sessionStartUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    private let logDirURL: URL?
    private let currentLogURL: URL?
    private let previousLogURL: URL?
    private let ioQueue = DispatchQueue(label: "com.alignai.liquidglass.diag.io", qos: .utility)

    private init() {
        _isEnabled = UserDefaults.standard.bool(forKey: Self.enabledStorageKey)
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let dir = caches.appendingPathComponent("AlignLiquidGlassDiag", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.logDirURL = dir
            let curr = dir.appendingPathComponent("session_current.log")
            let prev = dir.appendingPathComponent("session_previous.log")
            self.currentLogURL = curr
            self.previousLogURL = prev

            // Rotate previous session log once on process startup so the user can always view/share last session!
            if FileManager.default.fileExists(atPath: curr.path) {
                try? FileManager.default.removeItem(at: prev)
                try? FileManager.default.moveItem(at: curr, to: prev)
            }
        } else {
            self.logDirURL = nil
            self.currentLogURL = nil
            self.previousLogURL = nil
        }

        if _isEnabled {
            writeSessionHeader()
        }
    }

    public var isEnabled: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _isEnabled
        }
        set {
            lock.lock()
            let changed = (_isEnabled != newValue)
            _isEnabled = newValue
            lock.unlock()
            UserDefaults.standard.set(newValue, forKey: Self.enabledStorageKey)
            if changed && newValue {
                writeSessionHeader()
            }
            NotificationCenter.default.post(name: Self.diagnosticsDidUpdateNotification, object: nil)
        }
    }

    private func writeSessionHeader() {
        let env = LiquidGlassRuntime.evaluateEnvironment()
        let memGB = String(format: "%.1fGB", Double(ProcessInfo.processInfo.physicalMemory) / (1024.0 * 1024.0 * 1024.0))
        let osVer = ProcessInfo.processInfo.operatingSystemVersionString
        record(
            event: "SESSION_START",
            elementID: "engine",
            detail: "os=\(osVer) ram=\(memGB) tier=\(env.tier.rawValue) reason=\(env.reason.rawValue) hwHigh=\(LiquidGlassRuntime.isHighPerfHardware)"
        )
    }

    public static func currentResidentMemoryMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr: kern_return_t = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / (1024.0 * 1024.0)
    }

    public func currentSnapshot() -> LiquidGlassResourceSnapshot {
        let env = LiquidGlassRuntime.evaluateEnvironment()
        lock.lock()
        var copy = snapshot
        lock.unlock()
        copy.residentMemoryMB = Self.currentResidentMemoryMB()
        copy.currentTier = env.tier.rawValue
        copy.fallbackReason = env.reason.rawValue
        return copy
    }

    // MARK: - Lightweight Atomic Resource Counters (Always Accurate, ~10ns Lock)

    public func trackHostCreated(id: String, role: String, shape: String, variant: Int32) {
        lock.lock()
        snapshot.liveHostViews += 1
        snapshot.totalSurfacesCreated += 1
        let live = snapshot.liveHostViews
        let enabled = _isEnabled
        lock.unlock()
        if enabled {
            record(event: "CREATE", elementID: id, detail: "role=\(role) shape=\(shape) var=\(variant) liveHosts=\(live)")
        }
    }

    public func trackHostDestroyed(id: String, role: String) {
        lock.lock()
        snapshot.liveHostViews = max(0, snapshot.liveHostViews - 1)
        snapshot.totalSurfacesDestroyed += 1
        let live = snapshot.liveHostViews
        let enabled = _isEnabled
        lock.unlock()
        if enabled {
            record(event: "DESTROY", elementID: id, detail: "role=\(role) liveHosts=\(live)")
        }
    }

    public func trackIOSurfaceDelta(countDelta: Int, bytesDelta: Int) {
        lock.lock()
        snapshot.liveIOSurfaces = max(0, snapshot.liveIOSurfaces + countDelta)
        snapshot.liveIOSurfaceBytes = max(0, snapshot.liveIOSurfaceBytes + bytesDelta)
        lock.unlock()
    }

    public func trackBackdropState(textureCount: Int, bytes: Int, owner: String, ingestMs: Double? = nil) {
        lock.lock()
        snapshot.liveBackdropTextures = max(0, textureCount)
        snapshot.liveBackdropBytes = max(0, bytes)
        snapshot.currentBackdropOwner = owner
        if let ms = ingestMs {
            snapshot.lastBackdropIngestMs = ms
        }
        lock.unlock()
    }

    public func trackBatchRender(surfaceCount: Int, elapsedMs: Double) {
        lock.lock()
        snapshot.totalLiveFramesRendered += surfaceCount
        snapshot.lastBatchRenderMs = elapsedMs
        lock.unlock()
    }

    public func trackLifecycleEdge(_ kind: String, detail: String = "") {
        lock.lock()
        switch kind {
        case "ENTER_CAMERA": snapshot.cameraEnterCount += 1
        case "ENTER_BG": snapshot.backgroundCount += 1
        case "ENTER_FG": snapshot.foregroundCount += 1
        case "CMD_ERROR": snapshot.failedCommandBuffers += 1
        default: break
        }
        let enabled = _isEnabled
        let s = snapshot
        lock.unlock()
        if enabled {
            let mem = String(format: "%.1fMB", Self.currentResidentMemoryMB())
            record(
                event: kind,
                elementID: "lifecycle",
                detail: "\(detail) hosts=\(s.liveHostViews) ioSurf=\(s.liveIOSurfaces) bkgTex=\(s.liveBackdropTextures) owner=\(s.currentBackdropOwner) cmdErr=\(s.failedCommandBuffers) ram=\(mem)"
            )
        }
    }

    public func record(event: String, elementID: String, detail: String) {
        lock.lock()
        guard _isEnabled else {
            lock.unlock()
            return
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - sessionStartUptime
        let line = String(format: "[+%07.2fs] %-16s | %-18s | %@", elapsed, (event as NSString).utf8String ?? "", (elementID as NSString).utf8String ?? "", detail)
        ringLines.append(line)
        if ringLines.count > maxRingLines {
            ringLines.removeFirst(ringLines.count - maxRingLines)
        }
        let url = currentLogURL
        lock.unlock()

        if let url {
            ioQueue.async {
                let data = Data((line + "\n").utf8)
                if FileManager.default.fileExists(atPath: url.path),
                   let handle = try? FileHandle(forWritingTo: url) {
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: data)
                    try? handle.close()
                } else {
                    try? data.write(to: url, options: .atomic)
                }
            }
        }
    }

    public func loadCurrentSessionLog() -> String {
        lock.lock()
        let lines = ringLines
        lock.unlock()
        if !lines.isEmpty {
            return lines.joined(separator: "\n")
        }
        if let url = currentLogURL, let txt = try? String(contentsOf: url, encoding: .utf8), !txt.isEmpty {
            return txt
        }
        return "(Chưa có log phiên hiện tại — bật công tắc Ghi nhật ký chẩn đoán để bắt đầu ghi.)"
    }

    public func loadPreviousSessionLog() -> String {
        if let url = previousLogURL, let txt = try? String(contentsOf: url, encoding: .utf8), !txt.isEmpty {
            return txt
        }
        return "(Không có log từ phiên trước.)"
    }

    public func exportCombinedReportText() -> String {
        let s = currentSnapshot()
        let header = """
        === ALIGN LIQUID GLASS v3 DIAGNOSTIC REPORT ===
        OS: \(ProcessInfo.processInfo.operatingSystemVersionString)
        Tier: \(s.currentTier) (Fallback: \(s.fallbackReason))
        Live Hosts: \(s.liveHostViews) (Created: \(s.totalSurfacesCreated), Destroyed: \(s.totalSurfacesDestroyed))
        Live IOSurfaces: \(s.liveIOSurfaces) (\(String(format: "%.2f", Double(s.liveIOSurfaceBytes) / 1_048_576.0)) MB)
        Live Backdrop Textures: \(s.liveBackdropTextures) (\(String(format: "%.2f", Double(s.liveBackdropBytes) / 1_048_576.0)) MB, owner=\(s.currentBackdropOwner))
        Re-entries: camera=\(s.cameraEnterCount) bg=\(s.backgroundCount) fg=\(s.foregroundCount)
        CmdBuffer Errors: \(s.failedCommandBuffers) | Rendered Frames: \(s.totalLiveFramesRendered)
        Last GPU Timings: ingest=\(String(format: "%.2f", s.lastBackdropIngestMs))ms batch=\(String(format: "%.2f", s.lastBatchRenderMs))ms
        Resident RAM (phys_footprint): \(String(format: "%.1f", s.residentMemoryMB)) MB

        --- CURRENT SESSION LOG ---
        \(loadCurrentSessionLog())

        --- PREVIOUS SESSION LOG ---
        \(loadPreviousSessionLog())
        """
        return header
    }

    public func clearLogs() {
        lock.lock()
        ringLines.removeAll(keepingCapacity: false)
        let curr = currentLogURL
        let prev = previousLogURL
        lock.unlock()
        ioQueue.async {
            if let curr { try? FileManager.default.removeItem(at: curr) }
            if let prev { try? FileManager.default.removeItem(at: prev) }
        }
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
