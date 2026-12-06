import Foundation
import CoreGraphics

// MARK: - C-ABI Exact-Layout Swift Mirrors for NativeVideoMotionTracker.h (Zero Bridging Header Edits!)

public let NVMTDescriptorDimension: Int = 108

public let NVMTTrackStateLocked: Int32 = 0
public let NVMTTrackStateOccludedCoast: Int32 = 1
public let NVMTTrackStateReacquired: Int32 = 2
public let NVMTTrackStateLostHold: Int32 = 3

public let NVMTSmoothModeCinema: Int32 = 0
public let NVMTSmoothModeTight: Int32 = 1

@frozen
public struct NVMTDetectionC: Sendable {
    public var cx: Float
    public var cy: Float
    public var w: Float
    public var h: Float
    public var headY: Float
    public var confidence: Float
    public var categoryId: Int32
    public var reserved: Int32

    public init(
        cx: Float = 0,
        cy: Float = 0,
        w: Float = 0,
        h: Float = 0,
        headY: Float = -1.0,
        confidence: Float = 0,
        categoryId: Int32 = 0
    ) {
        self.cx = cx
        self.cy = cy
        self.w = w
        self.h = h
        self.headY = headY
        self.confidence = confidence
        self.categoryId = categoryId
        self.reserved = 0
    }
}

@frozen
public struct NVMTAnchorC: Sendable {
    public var frameIdx: Int32
    public var detIdx: Int32
    public var cx: Float
    public var cy: Float
    public var w: Float
    public var h: Float
    public var headY: Float
    public var categoryId: Int32

    public init(
        frameIdx: Int32,
        detIdx: Int32,
        cx: Float,
        cy: Float,
        w: Float,
        h: Float,
        headY: Float = -1.0,
        categoryId: Int32
    ) {
        self.frameIdx = frameIdx
        self.detIdx = detIdx
        self.cx = cx
        self.cy = cy
        self.w = w
        self.h = h
        self.headY = headY
        self.categoryId = categoryId
    }
}

@frozen
public struct NVMTTrackSampleC: Sendable {
    public var timestamp: Double
    public var cx: Float
    public var cy: Float
    public var w: Float
    public var h: Float
    public var headY: Float
    public var confidence: Float
    public var state: Int32
    public var matchedDetIdx: Int32

    public init() {
        self.timestamp = 0
        self.cx = 0.5
        self.cy = 0.5
        self.w = 0.2
        self.h = 0.2
        self.headY = -1.0
        self.confidence = 0
        self.state = NVMTTrackStateLostHold
        self.matchedDetIdx = -1
    }
}

@frozen
public struct NVMTTrackDiagnosticsC: Sendable {
    public var lockedCount: Int32
    public var occludedCount: Int32
    public var lostCount: Int32
    public var reacquireCount: Int32
    public var idSwitchRiskCount: Int32

    public init() {
        self.lockedCount = 0
        self.occludedCount = 0
        self.lostCount = 0
        self.reacquireCount = 0
        self.idSwitchRiskCount = 0
    }
}

@frozen
public struct NVMTPathConfigC: Sendable {
    public var srcWidth: Float
    public var srcHeight: Float
    public var outWidth: Float
    public var outHeight: Float
    public var targetSubjectHeightRatio: Float
    public var minCropSrcShortPx: Float
    public var headroomRatio: Float
    public var leadRoomGain: Float
    public var smoothnessMode: Int32
    public var isPersonSubject: Int32

    public init(
        srcWidth: Float,
        srcHeight: Float,
        outWidth: Float,
        outHeight: Float,
        targetSubjectHeightRatio: Float,
        minCropSrcShortPx: Float,
        headroomRatio: Float,
        leadRoomGain: Float,
        smoothnessMode: Int32,
        isPersonSubject: Int32
    ) {
        self.srcWidth = srcWidth
        self.srcHeight = srcHeight
        self.outWidth = outWidth
        self.outHeight = outHeight
        self.targetSubjectHeightRatio = targetSubjectHeightRatio
        self.minCropSrcShortPx = minCropSrcShortPx
        self.headroomRatio = headroomRatio
        self.leadRoomGain = leadRoomGain
        self.smoothnessMode = smoothnessMode
        self.isPersonSubject = isPersonSubject
    }
}

@frozen
public struct NVMTCameraSampleC: Sendable, Codable, Equatable {
    public var timestamp: Double
    public var cx: Float
    public var cy: Float
    public var cropW: Float
    public var cropH: Float
    public var rawZoom: Float
    public var hitZoomCap: Int32

    public init(
        timestamp: Double = 0,
        cx: Float = 0.5,
        cy: Float = 0.5,
        cropW: Float = 1.0,
        cropH: Float = 1.0,
        rawZoom: Float = 1.0,
        hitZoomCap: Int32 = 0
    ) {
        self.timestamp = timestamp
        self.cx = cx
        self.cy = cy
        self.cropW = cropW
        self.cropH = cropH
        self.rawZoom = rawZoom
        self.hitZoomCap = hitZoomCap
    }
}

// MARK: - Direct C-ABI @_silgen_name Bindings into NativeVideoMotionTracker.cpp

@_silgen_name("nvmt_downsample_nv12_luma_upright")
private func _nvmt_downsample_nv12_luma_upright(
    _ yPlane: UnsafePointer<UInt8>,
    _ rawWidth: Int32,
    _ rawHeight: Int32,
    _ yRowBytes: Int32,
    _ orientationCode: Int32,
    _ dstGray: UnsafeMutablePointer<UInt8>,
    _ dstWidth: Int32,
    _ dstHeight: Int32
)

@_silgen_name("nvmt_extract_nv12_descriptor")
private func _nvmt_extract_nv12_descriptor(
    _ yPlane: UnsafePointer<UInt8>,
    _ yRowBytes: Int32,
    _ cbcrPlane: UnsafePointer<UInt8>?,
    _ cbcrRowBytes: Int32,
    _ rawWidth: Int32,
    _ rawHeight: Int32,
    _ orientationCode: Int32,
    _ boxMinX: Float,
    _ boxMinY: Float,
    _ boxMaxX: Float,
    _ boxMaxY: Float,
    _ outDesc108: UnsafeMutablePointer<Float>
) -> Bool

@_silgen_name("nvmt_descriptor_cosine_distance")
private func _nvmt_descriptor_cosine_distance(
    _ descA: UnsafePointer<Float>,
    _ descB: UnsafePointer<Float>
) -> Float

@_silgen_name("nvmt_estimate_global_motion_luma")
private func _nvmt_estimate_global_motion_luma(
    _ prevGray: UnsafePointer<UInt8>,
    _ currGray: UnsafePointer<UInt8>,
    _ width: Int32,
    _ height: Int32,
    _ outNormDx: UnsafeMutablePointer<Float>,
    _ outNormDy: UnsafeMutablePointer<Float>,
    _ outInlierRatio: UnsafeMutablePointer<Float>
)

@_silgen_name("nvmt_associate_bidirectional")
private func _nvmt_associate_bidirectional(
    _ numFrames: Int32,
    _ timestamps: UnsafePointer<Double>,
    _ gmcDx: UnsafePointer<Float>?,
    _ gmcDy: UnsafePointer<Float>?,
    _ frameDetOffsets: UnsafePointer<Int32>,
    _ detections: UnsafeRawPointer?,
    _ detDescriptors: UnsafePointer<Float>?,
    _ numAnchors: Int32,
    _ anchors: UnsafeRawPointer,
    _ anchorDescriptors: UnsafePointer<Float>?,
    _ outTrack: UnsafeMutableRawPointer,
    _ outDiagnostics: UnsafeMutableRawPointer?
) -> Bool

@_silgen_name("nvmt_solve_l1_camera_path")
private func _nvmt_solve_l1_camera_path(
    _ numFrames: Int32,
    _ track: UnsafeRawPointer,
    _ config: UnsafeRawPointer,
    _ outPath: UnsafeMutableRawPointer,
    _ outHitZoomCapAny: UnsafeMutablePointer<Int32>?
) -> Bool

@_silgen_name("nvmt_evaluate_camera_path_pchip")
private func _nvmt_evaluate_camera_path_pchip(
    _ numFrames: Int32,
    _ path: UnsafeRawPointer,
    _ queryTimestamp: Double,
    _ srcAspect: Float,
    _ outAspect: Float,
    _ outCx: UnsafeMutablePointer<Float>,
    _ outCy: UnsafeMutablePointer<Float>,
    _ outCropW: UnsafeMutablePointer<Float>,
    _ outCropH: UnsafeMutablePointer<Float>
)

@_silgen_name("nvmt_track_visual_patch_bidirectional")
private func _nvmt_track_visual_patch_bidirectional(
    _ numFrames: Int32,
    _ lumaFramesFlat: UnsafePointer<UInt8>,
    _ width: Int32,
    _ height: Int32,
    _ gmcDx: UnsafePointer<Float>?,
    _ gmcDy: UnsafePointer<Float>?,
    _ anchorFrameIdx: Int32,
    _ anchorCx: Float,
    _ anchorCy: Float,
    _ anchorW: Float,
    _ anchorH: Float,
    _ categoryId: Int32,
    _ outVisualDets: UnsafeMutableRawPointer
) -> Bool

// MARK: - Safe Swift Facade

public enum NativeVideoMotionBridge {
    public static func downsampleNV12LumaUpright(
        yPlane: UnsafePointer<UInt8>,
        rawWidth: Int,
        rawHeight: Int,
        yRowBytes: Int,
        orientationCode: Int32,
        dstGray: inout [UInt8],
        dstWidth: Int,
        dstHeight: Int
    ) {
        guard rawWidth > 1, rawHeight > 1, dstWidth > 1, dstHeight > 1,
              dstGray.count >= dstWidth * dstHeight else { return }
        dstGray.withUnsafeMutableBufferPointer { dstBuf in
            guard let dstPtr = dstBuf.baseAddress else { return }
            _nvmt_downsample_nv12_luma_upright(
                yPlane,
                Int32(rawWidth),
                Int32(rawHeight),
                Int32(yRowBytes),
                orientationCode,
                dstPtr,
                Int32(dstWidth),
                Int32(dstHeight)
            )
        }
    }

    public static func extractNV12Descriptor(
        yPlane: UnsafePointer<UInt8>,
        yRowBytes: Int,
        cbcrPlane: UnsafePointer<UInt8>?,
        cbcrRowBytes: Int,
        rawWidth: Int,
        rawHeight: Int,
        orientationCode: Int32,
        uprightBox: CGRect
    ) -> [Float] {
        var desc = [Float](repeating: 0, count: NVMTDescriptorDimension)
        desc.withUnsafeMutableBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            _ = _nvmt_extract_nv12_descriptor(
                yPlane,
                Int32(yRowBytes),
                cbcrPlane,
                Int32(cbcrRowBytes),
                Int32(rawWidth),
                Int32(rawHeight),
                orientationCode,
                Float(uprightBox.minX),
                Float(uprightBox.minY),
                Float(uprightBox.maxX),
                Float(uprightBox.maxY),
                ptr
            )
        }
        return desc
    }

    public static func descriptorCosineDistance(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == NVMTDescriptorDimension, b.count == NVMTDescriptorDimension else {
            return 1.0
        }
        return a.withUnsafeBufferPointer { aBuf in
            b.withUnsafeBufferPointer { bBuf in
                guard let pa = aBuf.baseAddress, let pb = bBuf.baseAddress else { return 1.0 }
                return _nvmt_descriptor_cosine_distance(pa, pb)
            }
        }
    }

    public static func estimateGlobalMotion(
        prevGray: [UInt8],
        currGray: [UInt8],
        width: Int,
        height: Int
    ) -> (dx: Float, dy: Float, inlierRatio: Float) {
        guard width >= 32, height >= 32,
              prevGray.count >= width * height,
              currGray.count >= width * height else {
            return (0, 0, 0)
        }
        var dx: Float = 0
        var dy: Float = 0
        var inliers: Float = 0
        prevGray.withUnsafeBufferPointer { pBuf in
            currGray.withUnsafeBufferPointer { cBuf in
                guard let pPtr = pBuf.baseAddress, let cPtr = cBuf.baseAddress else { return }
                _nvmt_estimate_global_motion_luma(
                    pPtr, cPtr,
                    Int32(width), Int32(height),
                    &dx, &dy, &inliers
                )
            }
        }
        return (dx, dy, inliers)
    }

    public static func associateBidirectional(
        timestamps: [Double],
        gmcDx: [Float],
        gmcDy: [Float],
        frameDetOffsets: [Int32],
        detections: [NVMTDetectionC],
        detDescriptors: [Float],
        anchors: [NVMTAnchorC],
        anchorDescriptors: [Float]
    ) -> (track: [NVMTTrackSampleC], diagnostics: NVMTTrackDiagnosticsC)? {
        let numFrames = timestamps.count
        guard numFrames > 0,
              frameDetOffsets.count == numFrames + 1,
              !anchors.isEmpty else {
            return nil
        }

        let maxDetOffset = Int32(detections.count)
        var prevOffset: Int32 = 0
        for offset in frameDetOffsets {
            guard offset >= prevOffset && offset <= maxDetOffset else {
                return nil
            }
            prevOffset = offset
        }

        var outTrack = [NVMTTrackSampleC](repeating: NVMTTrackSampleC(), count: numFrames)
        var diag = NVMTTrackDiagnosticsC()

        let hasGMC = (gmcDx.count == numFrames && gmcDy.count == numFrames)
        let hasDetDesc = (!detections.isEmpty && detDescriptors.count == detections.count * NVMTDescriptorDimension)
        let hasAnchorDesc = (anchorDescriptors.count == anchors.count * NVMTDescriptorDimension)

        let ok: Bool = timestamps.withUnsafeBufferPointer { tsBuf in
            frameDetOffsets.withUnsafeBufferPointer { offBuf in
                anchors.withUnsafeBytes { ancBytes in
                    outTrack.withUnsafeMutableBytes { outBytes in
                        withUnsafeMutableBytes(of: &diag) { diagBytes in
                            guard let tsPtr = tsBuf.baseAddress,
                                  let offPtr = offBuf.baseAddress,
                                  let ancPtr = ancBytes.baseAddress,
                                  let outPtr = outBytes.baseAddress,
                                  let diagPtr = diagBytes.baseAddress else {
                                return false
                            }

                            let callWithDets: (UnsafeRawPointer?, UnsafePointer<Float>?, UnsafePointer<Float>?, UnsafePointer<Float>?, UnsafePointer<Float>?) -> Bool = { detPtr, detDescPtr, ancDescPtr, gxPtr, gyPtr in
                                _nvmt_associate_bidirectional(
                                    Int32(numFrames),
                                    tsPtr,
                                    gxPtr,
                                    gyPtr,
                                    offPtr,
                                    detPtr,
                                    detDescPtr,
                                    Int32(anchors.count),
                                    ancPtr,
                                    ancDescPtr,
                                    outPtr,
                                    diagPtr
                                )
                            }

                            return gmcDx.withUnsafeBufferPointer { gxBuf in
                                gmcDy.withUnsafeBufferPointer { gyBuf in
                                    detections.withUnsafeBytes { detBytes in
                                        detDescriptors.withUnsafeBufferPointer { ddBuf in
                                            anchorDescriptors.withUnsafeBufferPointer { adBuf in
                                                callWithDets(
                                                    detections.isEmpty ? nil : detBytes.baseAddress,
                                                    hasDetDesc ? ddBuf.baseAddress : nil,
                                                    hasAnchorDesc ? adBuf.baseAddress : nil,
                                                    hasGMC ? gxBuf.baseAddress : nil,
                                                    hasGMC ? gyBuf.baseAddress : nil
                                                )
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        return ok ? (outTrack, diag) : nil
    }

    public static func solveL1CameraPath(
        track: [NVMTTrackSampleC],
        config: NVMTPathConfigC
    ) -> (path: [NVMTCameraSampleC], hitZoomCapAny: Bool)? {
        let numFrames = track.count
        guard numFrames > 0 else { return nil }

        var cfg = config
        var outPath = [NVMTCameraSampleC](repeating: NVMTCameraSampleC(), count: numFrames)
        var hitCap: Int32 = 0

        let ok: Bool = track.withUnsafeBytes { trkBytes in
            withUnsafeBytes(of: &cfg) { cfgBytes in
                outPath.withUnsafeMutableBytes { outBytes in
                    guard let trkPtr = trkBytes.baseAddress,
                          let cfgPtr = cfgBytes.baseAddress,
                          let outPtr = outBytes.baseAddress else {
                        return false
                    }
                    return _nvmt_solve_l1_camera_path(
                        Int32(numFrames),
                        trkPtr,
                        cfgPtr,
                        outPtr,
                        &hitCap
                    )
                }
            }
        }

        return ok ? (outPath, hitCap != 0) : nil
    }

    public static func evaluateCameraPathPCHIP(
        path: [NVMTCameraSampleC],
        at timestamp: Double,
        srcAspect: Float,
        outAspect: Float
    ) -> CGRect {
        guard !path.isEmpty else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        var cx: Float = 0.5
        var cy: Float = 0.5
        var cw: Float = 1.0
        var ch: Float = 1.0
        path.withUnsafeBytes { pBytes in
            guard let ptr = pBytes.baseAddress else { return }
            _nvmt_evaluate_camera_path_pchip(
                Int32(path.count),
                ptr,
                timestamp,
                srcAspect,
                outAspect,
                &cx,
                &cy,
                &cw,
                &ch
            )
        }
        let minX = max(0.0, min(1.0 - Double(cw), Double(cx) - Double(cw) * 0.5))
        let minY = max(0.0, min(1.0 - Double(ch), Double(cy) - Double(ch) * 0.5))
        return CGRect(x: minX, y: minY, width: Double(cw), height: Double(ch))
    }

    public static func trackVisualPatchBidirectional(
        numFrames: Int,
        lumaFramesFlat: [UInt8],
        width: Int,
        height: Int,
        gmcDx: [Float],
        gmcDy: [Float],
        anchorFrameIdx: Int,
        anchorBox: CGRect,
        categoryId: Int32
    ) -> [NVMTDetectionC]? {
        guard numFrames > 0, width >= 16, height >= 16,
              lumaFramesFlat.count >= numFrames * width * height else {
            return nil
        }
        var outDets = [NVMTDetectionC](repeating: NVMTDetectionC(), count: numFrames)
        let ok: Bool = lumaFramesFlat.withUnsafeBufferPointer { lumaBuf in
            gmcDx.withUnsafeBufferPointer { dxBuf in
                gmcDy.withUnsafeBufferPointer { dyBuf in
                    outDets.withUnsafeMutableBytes { outBytes in
                        guard let lumaPtr = lumaBuf.baseAddress,
                              let outPtr = outBytes.baseAddress else {
                            return false
                        }
                        return _nvmt_track_visual_patch_bidirectional(
                            Int32(numFrames),
                            lumaPtr,
                            Int32(width),
                            Int32(height),
                            dxBuf.count == numFrames ? dxBuf.baseAddress : nil,
                            dyBuf.count == numFrames ? dyBuf.baseAddress : nil,
                            Int32(anchorFrameIdx),
                            Float(anchorBox.midX),
                            Float(anchorBox.midY),
                            Float(max(0.03, anchorBox.width)),
                            Float(max(0.03, anchorBox.height)),
                            categoryId,
                            outPtr
                        )
                    }
                }
            }
        }
        return ok ? outDets : nil
    }
}
