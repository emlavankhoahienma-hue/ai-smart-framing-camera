//
//  NativeHorizonLockBridge.swift
//  AISmartFramingCamera
//
//  C-ABI Swift bindings for NativeHorizonLockCore.cpp (zero bridging-header edits).
//

import Foundation

@frozen
public struct NHLCTransformOutputC: Sendable, Equatable {
    public var rollRadians: Float
    public var zoomScale: Float
    public var shakeNormX: Float
    public var shakeNormY: Float
    public var rollDegreesDisplay: Float
    public var isOverheadFrozen: Int32

    public init(
        rollRadians: Float = 0,
        zoomScale: Float = 1.0,
        shakeNormX: Float = 0,
        shakeNormY: Float = 0,
        rollDegreesDisplay: Float = 0,
        isOverheadFrozen: Int32 = 0
    ) {
        self.rollRadians = rollRadians
        self.zoomScale = zoomScale
        self.shakeNormX = shakeNormX
        self.shakeNormY = shakeNormY
        self.rollDegreesDisplay = rollDegreesDisplay
        self.isOverheadFrozen = isOverheadFrozen
    }
}

@_silgen_name("nhlc_create")
public func nhlc_create() -> UnsafeMutableRawPointer?

@_silgen_name("nhlc_destroy")
public func nhlc_destroy(_ handle: UnsafeMutableRawPointer?)

@_silgen_name("nhlc_reset")
public func nhlc_reset(_ handle: UnsafeMutableRawPointer?)

@_silgen_name("nhlc_push_quaternion")
public func nhlc_push_quaternion(
    _ handle: UnsafeMutableRawPointer?,
    _ qw: Double,
    _ qx: Double,
    _ qy: Double,
    _ qz: Double,
    _ timestampSec: Double
)

@_silgen_name("nhlc_compute_transform")
public func nhlc_compute_transform(
    _ handle: UnsafeMutableRawPointer?,
    _ srcW: Float,
    _ srcH: Float,
    _ dstW: Float,
    _ dstH: Float,
    _ isVideoAspectFit: Bool,
    _ constantCircle360: Bool
) -> NHLCTransformOutputC

@_silgen_name("nhlc_exact_inscribed_zoom")
public func nhlc_exact_inscribed_zoom(
    _ srcW: Float,
    _ srcH: Float,
    _ dstW: Float,
    _ dstH: Float,
    _ isVideoAspectFit: Bool,
    _ rollRadians: Float,
    _ shakeNormX: Float,
    _ shakeNormY: Float,
    _ uvMargin: Float
) -> Float

@_silgen_name("nhlc_constant_360_zoom")
public func nhlc_constant_360_zoom(
    _ srcW: Float,
    _ srcH: Float,
    _ dstW: Float,
    _ dstH: Float,
    _ isVideoAspectFit: Bool,
    _ maxShakeNorm: Float,
    _ uvMargin: Float
) -> Float
