//
//  NativeMainSubjectBridge.swift
//  AISmartFramingCamera
//
//  C-ABI Swift bridge for NativeMainSubjectTracker.cpp (zero bridging-header edits).
//

import Foundation
import CoreVideo
import CoreGraphics

public let NMSTStateIdle: Int32 = 0
public let NMSTStateLocked: Int32 = 1
public let NMSTStateOccludedCoast: Int32 = 2
public let NMSTStateReacquired: Int32 = 3
public let NMSTStateLost: Int32 = 4

@frozen
public struct NMSTTrackResultC: Sendable {
    public var cx: Float
    public var cy: Float
    public var w: Float
    public var h: Float
    public var confidence: Float
    public var state: Int32

    public init(
        cx: Float = 0.5,
        cy: Float = 0.5,
        w: Float = 0.22,
        h: Float = 0.22,
        confidence: Float = 0,
        state: Int32 = NMSTStateIdle
    ) {
        self.cx = cx
        self.cy = cy
        self.w = w
        self.h = h
        self.confidence = confidence
        self.state = state
    }

    public var normalizedRect: CGRect {
        let rw = CGFloat(max(0.04, min(0.96, w)))
        let rh = CGFloat(max(0.04, min(0.96, h)))
        let rx = CGFloat(cx) - rw * 0.5
        let ry = CGFloat(cy) - rh * 0.5
        return MainSubjectTrackerMath.clampNormalizedRect(CGRect(x: rx, y: ry, width: rw, height: rh))
    }
}

@_silgen_name("nmst_create")
public func nmst_create() -> UnsafeMutableRawPointer?

@_silgen_name("nmst_destroy")
public func nmst_destroy(_ handle: UnsafeMutableRawPointer?)

@_silgen_name("nmst_downsample_y_plane")
public func nmst_downsample_y_plane(
    _ srcY: UnsafePointer<UInt8>,
    _ srcW: Int32,
    _ srcH: Int32,
    _ srcRowBytes: Int32,
    _ dstY: UnsafeMutablePointer<UInt8>,
    _ dstW: Int32,
    _ dstH: Int32
)

@_silgen_name("nmst_downsample_bgra_to_y")
public func nmst_downsample_bgra_to_y(
    _ srcBGRA: UnsafePointer<UInt8>,
    _ srcW: Int32,
    _ srcH: Int32,
    _ srcRowBytes: Int32,
    _ dstY: UnsafeMutablePointer<UInt8>,
    _ dstW: Int32,
    _ dstH: Int32
)

@_silgen_name("nmst_init_target")
public func nmst_init_target(
    _ handle: UnsafeMutableRawPointer?,
    _ luma: UnsafePointer<UInt8>,
    _ width: Int32,
    _ height: Int32,
    _ cx: Float,
    _ cy: Float,
    _ w: Float,
    _ h: Float,
    _ timestampSec: Double
) -> Bool

@_silgen_name("nmst_predict_gyro")
public func nmst_predict_gyro(
    _ handle: UnsafeMutableRawPointer?,
    _ prevQw: Double, _ prevQx: Double, _ prevQy: Double, _ prevQz: Double,
    _ currQw: Double, _ currQx: Double, _ currQy: Double, _ currQz: Double,
    _ fovVerticalDeg: Float,
    _ aspectWidthOverHeight: Float,
    _ zoomRatio: Float,
    _ timestampSec: Double
) -> NMSTTrackResultC

@_silgen_name("nmst_update_visual")
public func nmst_update_visual(
    _ handle: UnsafeMutableRawPointer?,
    _ luma: UnsafePointer<UInt8>,
    _ width: Int32,
    _ height: Int32,
    _ zoomRatio: Float,
    _ timestampSec: Double
) -> NMSTTrackResultC

@_silgen_name("nmst_assist_reanchor")
public func nmst_assist_reanchor(
    _ handle: UnsafeMutableRawPointer?,
    _ luma: UnsafePointer<UInt8>,
    _ width: Int32,
    _ height: Int32,
    _ cx: Float,
    _ cy: Float,
    _ w: Float,
    _ h: Float
)

/// Zero-copy CVPixelBuffer Y-plane (NV12) or BGRA luma extractor into a reusable `dst` buffer.
public enum NativeLumaExtractor {
    @discardableResult
    public static func extract(
        from pixelBuffer: CVPixelBuffer,
        into dst: inout [UInt8],
        dstWidth: Int,
        dstHeight: Int
    ) -> Bool {
        guard dstWidth > 0, dstHeight > 0 else { return false }
        let required = dstWidth * dstHeight
        if dst.count != required {
            dst = [UInt8](repeating: 0, count: required)
        }
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else {
            return false
        }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let fmt = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let isNV12 = (fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange || fmt == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        let planeCount = CVPixelBufferGetPlaneCount(pixelBuffer)
        if isNV12 && planeCount >= 2 {
            guard let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)?.assumingMemoryBound(to: UInt8.self) else {
                return false
            }
            let srcW = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
            let srcH = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
            let stride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
            guard srcW > 0, srcH > 0, stride >= srcW else {
                return false
            }
            dst.withUnsafeMutableBufferPointer { outBuf in
                guard let outPtr = outBuf.baseAddress else { return }
                nmst_downsample_y_plane(base, Int32(srcW), Int32(srcH), Int32(stride), outPtr, Int32(dstWidth), Int32(dstHeight))
            }
            return true
        } else if fmt == kCVPixelFormatType_32BGRA {
            guard let base = CVPixelBufferGetBaseAddress(pixelBuffer)?.assumingMemoryBound(to: UInt8.self) else {
                return false
            }
            let srcW = CVPixelBufferGetWidth(pixelBuffer)
            let srcH = CVPixelBufferGetHeight(pixelBuffer)
            let stride = CVPixelBufferGetBytesPerRow(pixelBuffer)
            guard srcW > 0, srcH > 0, stride >= srcW * 4 else {
                return false
            }
            dst.withUnsafeMutableBufferPointer { outBuf in
                guard let outPtr = outBuf.baseAddress else { return }
                nmst_downsample_bgra_to_y(base, Int32(srcW), Int32(srcH), Int32(stride), outPtr, Int32(dstWidth), Int32(dstHeight))
            }
            return true
        }
        return false
    }
}
