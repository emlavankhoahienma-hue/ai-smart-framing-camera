//
//  HorizonLock360Engine.swift
//  AISmartFramingCamera
//
//  Samsung Galaxy S26 Ultra-grade 360-Degree Horizon Lock Service powered by NativeHorizonLockCore (C++20).
//  - Subscribes to existing 200Hz `DeviceMotionService` (zero edits to DeviceMotionService.swift!).
//  - Supplies mathematically proven zero-black-pixel parameters to ALL 3 rendering paths:
//      1. Live 60fps Metal Preview (`CameraPreviewView` -> `UnifiedMetalColorEngine`)
//      2. Video Recording (`DualCameraAssetRecorder` / `EffectVideoAssetRecorder`)
//      3. Still Photo Capture (`UltraWideWarpEngine`)
//  - Zero idle cost when disabled (immediately unsubscribes & sleeps 200Hz CoreMotion).
//

import Foundation
import CoreGraphics
import simd
#if canImport(Combine)
import Combine
#endif
#if canImport(QuartzCore)
import QuartzCore
#endif

/// Isolated lightweight HUD telemetry for the 360-degree Horizon Lock badge (zero CameraMainView redraws).
#if canImport(Combine)
@MainActor
public final class HorizonLockHUDState: ObservableObject {
    @Published public private(set) var rollDegrees: Double = 0.0
    @Published public private(set) var isOverheadFrozen: Bool = false

    public init() {}

    public func sync(rollDegrees nextDeg: Double, isOverheadFrozen frozen: Bool) {
        if abs(nextDeg - rollDegrees) >= 0.45 || frozen != isOverheadFrozen {
            rollDegrees = nextDeg
            isOverheadFrozen = frozen
        }
    }

    public func reset() {
        rollDegrees = 0.0
        isOverheadFrozen = false
    }
}
#endif

public final class HorizonLock360Engine: @unchecked Sendable {
    public static let shared = HorizonLock360Engine()

    private let lock = NSLock()
    private var cppHandle: UnsafeMutableRawPointer? = nil
    private var activeFlag: Bool = false
    private var constant360Flag: Bool = false
    private var subscriptionID: UUID? = nil
    private var lastHUDPublishTime: CFTimeInterval = 0
    private var _onHUDUpdate: (@Sendable (Double, Bool) -> Void)?

    public var onHUDUpdate: (@Sendable (Double, Bool) -> Void)? {
        get { lock.withLock { _onHUDUpdate } }
        set { lock.withLock { _onHUDUpdate = newValue } }
    }

    public init() {}

    deinit {
        let subToRemove: UUID? = lock.withLock {
            let old = subscriptionID
            subscriptionID = nil
            activeFlag = false
            if let h = cppHandle {
                nhlc_destroy(h)
                cppHandle = nil
            }
            return old
        }
        #if canImport(UIKit)
        if let subToRemove {
            DeviceMotionService.shared.unsubscribe(subToRemove)
        }
        #else
        _ = subToRemove
        #endif
    }

    public var isActive: Bool {
        lock.withLock { activeFlag }
    }

    /// Enables or disables 360-degree Horizon Lock.
    /// Defaults to tight dynamic zero-black inscribed zoom (`useConstant360Scale = false`) so upright shooting
    /// stays at ~1.00x (zero unwanted zoom-in!) while smoothly expanding only when actually tilting (0px black borders).
    public func setEnabled(_ enabled: Bool, useConstant360Scale: Bool = false) {
        var oldSubID: UUID? = nil
        var shouldSubscribe = false

        lock.withLock {
            constant360Flag = useConstant360Scale
            if enabled {
                if cppHandle == nil {
                    cppHandle = nhlc_create()
                } else if !activeFlag {
                    nhlc_reset(cppHandle)
                }
                if !activeFlag {
                    activeFlag = true
                    shouldSubscribe = (subscriptionID == nil)
                }
            } else {
                activeFlag = false
                oldSubID = subscriptionID
                subscriptionID = nil
                if let h = cppHandle {
                    nhlc_destroy(h)
                    cppHandle = nil
                }
            }
        }

        #if canImport(UIKit)
        if let oldSubID {
            DeviceMotionService.shared.unsubscribe(oldSubID)
        }
        if shouldSubscribe {
            let subID = DeviceMotionService.shared.subscribe { [weak self] sample in
                self?.ingestMotionSample(sample)
            }
            let keep = lock.withLock { () -> Bool in
                guard activeFlag, subscriptionID == nil else { return false }
                subscriptionID = subID
                return true
            }
            if !keep {
                DeviceMotionService.shared.unsubscribe(subID)
            }
        }
        #else
        _ = (oldSubID, shouldSubscribe)
        #endif
    }

    public func updateConstant360Mode(_ constant360: Bool) {
        lock.withLock {
            constant360Flag = constant360
        }
    }

    /// Computes exact zero-black-pixel Horizon Lock parameters for the given source & destination dimensions.
    public func currentRenderParams(
        srcWidth: Int,
        srcHeight: Int,
        dstWidth: Int,
        dstHeight: Int,
        isVideoAspectFit: Bool = false
    ) -> NHLCTransformOutputC {
        lock.withLock {
            guard activeFlag, let h = cppHandle else {
                return NHLCTransformOutputC()
            }
            return nhlc_compute_transform(
                h,
                Float(max(1, srcWidth)),
                Float(max(1, srcHeight)),
                Float(max(1, dstWidth)),
                Float(max(1, dstHeight)),
                isVideoAspectFit,
                constant360Flag
            )
        }
    }

    #if canImport(UIKit)
    private func ingestMotionSample(_ sample: TrackingMotionSample) {
        let q = sample.deviceToWorld
        let now = CACurrentMediaTime()
        let hudPayload: (Double, Bool, (@Sendable (Double, Bool) -> Void)?)? = lock.withLock {
            guard activeFlag, let h = cppHandle else { return nil }
            nhlc_push_quaternion(h, q.real, q.imag.x, q.imag.y, q.imag.z, sample.timestamp)
            if (now - lastHUDPublishTime) >= (1.0 / 30.0) {
                lastHUDPublishTime = now
                let out = nhlc_compute_transform(h, 1080, 1920, 1080, 1920, false, constant360Flag)
                return (Double(out.rollDegreesDisplay), out.isOverheadFrozen != 0, _onHUDUpdate)
            }
            return nil
        }
        if let p = hudPayload {
            p.2?(p.0, p.1)
        }
    }
    #endif
}
