import Foundation
import CoreGraphics

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("[FAIL] \(message)\n", stderr)
        exit(1)
    }
}

private func testStructABISizeParity() {
    expect(MemoryLayout<NVMTDetectionC>.size == 32, "NVMTDetectionC must be 32 bytes")
    expect(MemoryLayout<NVMTAnchorC>.size == 32, "NVMTAnchorC must be 32 bytes")
    expect(MemoryLayout<NVMTTrackSampleC>.size == 40, "NVMTTrackSampleC must be 40 bytes")
    expect(MemoryLayout<NVMTTrackDiagnosticsC>.size == 20, "NVMTTrackDiagnosticsC must be 20 bytes")
    expect(MemoryLayout<NVMTPathConfigC>.size == 40, "NVMTPathConfigC must be 40 bytes")
    expect(MemoryLayout<NVMTCameraSampleC>.size == 32, "NVMTCameraSampleC must be 32 bytes")
    print("[PASS] testStructABISizeParity (32/32/40/20/40/32 bytes)")
}

private func testCoordinateMapperAll8TransformsAndCoreImage() {
    let cases: [(CGAffineTransform, Int32)] = [
        (CGAffineTransform(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0), 1),
        (CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 0, ty: 0), 2),
        (CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 0, ty: 0), 3),
        (CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 0), 4),
        (CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0), 5),
        (CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0), 6),
        (CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: 0, ty: 0), 7),
        (CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0), 8),
    ]
    for (t, expected) in cases {
        let code = VideoUprightCoordinateMapper.exifOrientationCode(from: t)
        expect(code == expected, "Transform \(t) expected EXIF \(expected), got \(code)")
    }

    // 1920x1080 portrait-recorded (.right transform) -> upright 1080x1920
    let portraitSize = VideoUprightCoordinateMapper.uprightSize(
        naturalSize: CGSize(width: 1920, height: 1080),
        preferredTransform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)
    )
    expect(portraitSize == CGSize(width: 1080, height: 1920), "Rotated portrait size should be 1080x1920")

    // Vision bottom-left (y=0.1, h=0.2) -> Upright top-left (y=0.7, h=0.2)
    let topLeft = VideoUprightCoordinateMapper.visionToUprightTopLeft(CGRect(x: 0.25, y: 0.10, width: 0.30, height: 0.20))
    expect(abs(topLeft.minX - 0.25) < 1e-6, "Vision X preserved")
    expect(abs(topLeft.minY - 0.70) < 1e-6, "Vision Y flipped cleanly")

    // Upright top-left (y=0.0, h=0.25) -> CoreImage bottom-left (y = 1080 * 0.75 = 810, h = 270)
    let ciRect = VideoUprightCoordinateMapper.uprightNormalizedToCoreImagePixelRect(
        CGRect(x: 0.10, y: 0.0, width: 0.50, height: 0.25),
        uprightPixelSize: CGSize(width: 1920, height: 1080)
    )
    expect(abs(ciRect.origin.x - 192.0) < 1e-3, "CI crop X")
    expect(abs(ciRect.origin.y - 810.0) < 1e-3, "CI crop Y top band maps to top of CI coordinates")
    expect(abs(ciRect.width - 960.0) < 1e-3 && abs(ciRect.height - 270.0) < 1e-3, "CI crop size")

    // Clamped out-of-bounds upright rect stays strictly inside image bounds
    let clampedCI = VideoUprightCoordinateMapper.uprightNormalizedToCoreImagePixelRect(
        CGRect(x: -0.2, y: 0.85, width: 1.5, height: 0.5),
        uprightPixelSize: CGSize(width: 1920, height: 1080)
    )
    expect(clampedCI.minX >= 0 && clampedCI.minY >= 0, "CI clamp min >= 0")
    expect(clampedCI.maxX <= 1920.001 && clampedCI.maxY <= 1080.001, "CI clamp max <= extent")

    let viewBox = VideoUprightCoordinateMapper.uprightNormalizedToViewRect(
        CGRect(x: 0.25, y: 0.20, width: 0.50, height: 0.40),
        in: CGSize(width: 400, height: 300)
    )
    expect(abs(viewBox.minX - 100) < 1e-4 && abs(viewBox.minY - 60) < 1e-4, "View box origin")
    expect(abs(viewBox.width - 200) < 1e-4 && abs(viewBox.height - 120) < 1e-4, "View box size")
    print("[PASS] testCoordinateMapperAll8TransformsAndCoreImage")
}

private func testSourcePixelZoomPolicy() {
    // 4K landscape -> 9:16 produces 1080x1920 even dimensions and leverages 4K headroom (~691px = 3.1x crisp zoom)
    let out4Kto916 = SourcePixelZoomPolicy.computeOutputSize(
        uprightSourceSize: CGSize(width: 3840, height: 2160),
        aspect: .ratio9_16
    )
    expect(out4Kto916 == CGSize(width: 1080, height: 1920), "4K 16:9 -> 9:16 should be 1080x1920, got \(out4Kto916)")
    let cap4K = SourcePixelZoomPolicy.minimumSourceShortPixels(
        uprightSourceSize: CGSize(width: 3840, height: 2160),
        outputSize: out4Kto916
    )
    expect(abs(cap4K - 691.2) < 2.0, "4K zoom cap must leverage 4K headroom (~691px), got \(cap4K)")

    // 1080p landscape -> 9:16 produces 1080x1920 and cap ~594px
    let out1080to916 = SourcePixelZoomPolicy.computeOutputSize(
        uprightSourceSize: CGSize(width: 1920, height: 1080),
        aspect: .ratio9_16
    )
    expect(out1080to916 == CGSize(width: 1080, height: 1920), "1080p 16:9 -> 9:16 should be 1080x1920, got \(out1080to916)")
    let cap1080 = SourcePixelZoomPolicy.minimumSourceShortPixels(
        uprightSourceSize: CGSize(width: 1920, height: 1080),
        outputSize: out1080to916
    )
    expect(abs(cap1080 - 594.0) < 1.0, "1080p zoom cap must be ~594px, got \(cap1080)")

    // 4K portrait -> 9:16 stays full 4K portrait 2160x3840 for export, while live preview caps cleanly at 1080x1920
    let out4KPortrait = SourcePixelZoomPolicy.computeOutputSize(
        uprightSourceSize: CGSize(width: 2160, height: 3840),
        aspect: .ratio9_16
    )
    expect(out4KPortrait == CGSize(width: 2160, height: 3840), "4K portrait -> 9:16 stays 2160x3840, got \(out4KPortrait)")
    let preview4K = SourcePixelZoomPolicy.previewRenderSize(for: out4KPortrait)
    expect(preview4K == CGSize(width: 1080, height: 1920), "4K portrait live preview must cap at 1080x1920, got \(preview4K)")

    // All aspect ratios produce strictly even >= 2 dimensions
    for ratio in MotionTrackAspectRatio.allCases {
        let sz = SourcePixelZoomPolicy.computeOutputSize(
            uprightSourceSize: CGSize(width: 1920, height: 1080),
            aspect: ratio
        )
        expect(Int(sz.width) % 2 == 0 && Int(sz.height) % 2 == 0, "Output size must be even for \(ratio.rawValue)")
        expect(sz.width >= 2 && sz.height >= 2, "Output size valid for \(ratio.rawValue)")
    }

    // Adaptive FPS step-down on long / constrained clips
    expect(SourcePixelZoomPolicy.recommendedAnalysisFPS(durationSeconds: 30, isLowMemoryOrThermal: false) == 12.0, "Short clip 12fps")
    expect(SourcePixelZoomPolicy.recommendedAnalysisFPS(durationSeconds: 90, isLowMemoryOrThermal: false) == 10.0, "Medium clip 10fps")
    expect(SourcePixelZoomPolicy.recommendedAnalysisFPS(durationSeconds: 200, isLowMemoryOrThermal: false) == 7.0, "Long clip 7fps")
    expect(SourcePixelZoomPolicy.recommendedAnalysisFPS(durationSeconds: 30, isLowMemoryOrThermal: true) <= 8.5, "Constrained clip stepped down")
    print("[PASS] testSourcePixelZoomPolicy")
}

private func makeSwiftUnitDesc(channel: Int) -> [Float] {
    var v = [Float](repeating: 0.08, count: NVMTDescriptorDimension)
    for i in stride(from: channel, to: NVMTDescriptorDimension, by: 3) {
        v[i] = 1.0
    }
    let norm = sqrt(v.reduce(0) { $0 + $1 * $1 })
    return v.map { $0 / max(1e-6, norm) }
}

private func testGraphSolveMultiAnchorAndSidecarRoundTrip() {
    let frameCount = 60
    var timestamps: [Double] = []
    var gmcDx: [Float] = []
    var gmcDy: [Float] = []
    var offsets: [Int32] = [0]
    var dets: [CachedTrackDetection] = []
    var descsFlat: [Float] = []

    let desc0 = makeSwiftUnitDesc(channel: 0)
    let desc1 = makeSwiftUnitDesc(channel: 1)

    for f in 0..<frameCount {
        timestamps.append(Double(f) / 15.0)
        gmcDx.append(0)
        gmcDy.append(0)
        let u = Float(f) / Float(frameCount - 1)
        let dA = CachedTrackDetection(
            cx: 0.22 + 0.56 * u,
            cy: 0.50,
            w: 0.14,
            h: 0.34,
            headY: 0.33,
            confidence: 0.92,
            categoryRaw: MotionSubjectCategory.person.rawValue,
            label: "Người"
        )
        let dB = CachedTrackDetection(
            cx: 0.78 - 0.56 * u,
            cy: 0.50,
            w: 0.14,
            h: 0.34,
            headY: 0.33,
            confidence: 0.90,
            categoryRaw: MotionSubjectCategory.person.rawValue,
            label: "Người"
        )
        dets.append(dA)
        dets.append(dB)
        descsFlat.append(contentsOf: desc0)
        descsFlat.append(contentsOf: desc1)
        offsets.append(Int32(dets.count))
    }

    let key = "test_roundtrip_\(UUID().uuidString.prefix(8))"
    let graph = CachedVideoTrackGraph(
        assetCacheKey: key,
        uprightWidth: 1920,
        uprightHeight: 1080,
        durationSeconds: 4.0,
        analysisFPS: 15.0,
        timestamps: timestamps,
        gmcDx: gmcDx,
        gmcDy: gmcDy,
        frameDetOffsets: offsets,
        detections: dets,
        descriptorsFlat: descsFlat
    )

    let initAnchor = MotionTrackUserAnchor(
        timestamp: timestamps[10],
        frameIndex: 10,
        detIndex: 0,
        boundingBox: dets[20].boundingBox,
        headY: 0.33,
        category: .person,
        descriptor: desc0,
        isInitialAnchor: true
    )

    let config916 = MotionTrackConfig(aspectRatio: .ratio9_16, framingScale: .medium, smoothness: .cinema)
    guard let result = graph.solveTrackAndCameraPath(anchors: [initAnchor], config: config916) else {
        expect(false, "solveTrackAndCameraPath returned nil")
        return
    }
    expect(result.cameraPath.count == frameCount, "Solved path count must match frameCount")
    expect(result.outputSize == CGSize(width: 1080, height: 1920), "Solved output size must be 1080x1920")
    expect(result.diagnostics.lockedFrames >= 55, "Should stay locked across clean clip")

    // VFR export plan evaluation must stay strictly inside [0, 1]
    let plan = result.exportPlan
    for i in 0...100 {
        let t = Double(i) * 0.04
        let crop = plan.normalizedCropRect(at: t)
        expect(crop.minX >= -1e-4 && crop.minY >= -1e-4, "Crop min in bounds at t=\(t)")
        expect(crop.maxX <= 1.0001 && crop.maxY <= 1.0001, "Crop max in bounds at t=\(t)")
        expect(crop.width > 0.05 && crop.height > 0.05, "Crop non-degenerate at t=\(t)")
    }

    // Instant in-memory aspect switch to 1:1 must complete fast and change outputSize to 1080x1080
    let config11 = MotionTrackConfig(aspectRatio: .ratio1_1, framingScale: .close, smoothness: .tight)
    guard let result11 = graph.solveTrackAndCameraPath(anchors: [initAnchor], config: config11) else {
        expect(false, "1:1 recompute failed")
        return
    }
    expect(result11.outputSize == CGSize(width: 1080, height: 1080), "1:1 output size should be 1080x1080")

    // Sidecar binary plist save / load / remove round-trip
    let payload = MotionTrackSidecarPayload(graph: graph, anchors: [initAnchor], config: config916)
    MotionTrackSidecarStore.save(payload)
    defer { MotionTrackSidecarStore.remove(forKey: key) }

    guard let loaded = MotionTrackSidecarStore.load(forKey: key) else {
        expect(false, "Sidecar load returned nil")
        return
    }
    expect(loaded.graph.frameCount == frameCount, "Loaded graph frameCount parity")
    expect(loaded.graph.detections.count == dets.count, "Loaded graph detection count parity")
    expect(loaded.anchors.count == 1 && loaded.config == config916, "Loaded anchor/config parity")

    // Empty-YOLO arbitrary-object graph fused with visual tracker detections -> must lock & pan smoothly!
    let emptySemanticGraph = CachedVideoTrackGraph(
        assetCacheKey: "custom_obj_test",
        uprightWidth: 2160,
        uprightHeight: 3840,
        durationSeconds: 4.0,
        analysisFPS: 15.0,
        timestamps: timestamps,
        gmcDx: gmcDx,
        gmcDy: gmcDy,
        frameDetOffsets: [Int32](repeating: 0, count: frameCount + 1),
        detections: [],
        descriptorsFlat: []
    )
    let visualPerFrame: [(det: CachedTrackDetection, descriptor: [Float]?)?] = (0..<frameCount).map { f in
        let u = Float(f) / Float(frameCount - 1)
        let det = CachedTrackDetection(
            cx: 0.22 + 0.56 * u,
            cy: 0.48 + 0.14 * sin(u * 3.14159),
            w: 0.18,
            h: 0.14,
            headY: -1.0,
            confidence: 0.90,
            categoryRaw: MotionSubjectCategory.custom.rawValue,
            label: "Vật thể"
        )
        return (det, desc0)
    }
    let fusedGraph = emptySemanticGraph.mergingVisualDetections(visualPerFrame)
    let customAnchor = MotionTrackUserAnchor(
        timestamp: timestamps[0],
        frameIndex: 0,
        detIndex: 0,
        boundingBox: visualPerFrame[0]!.det.boundingBox,
        headY: nil,
        category: .custom,
        descriptor: desc0,
        isInitialAnchor: true
    )
    guard let customRes = fusedGraph.solveTrackAndCameraPath(anchors: [customAnchor], config: config916) else {
        expect(false, "Custom object fused graph solve failed")
        return
    }
    expect(customRes.diagnostics.lockedFrames == frameCount, "Custom object must stay locked all \(frameCount) frames")
    let camXs = customRes.cameraPath.map(\.cx)
    let spanX = (camXs.max() ?? 0) - (camXs.min() ?? 0)
    expect(spanX >= 0.40, "Camera must actively pan to track moving custom object (spanX=\(spanX))")
    print("[PASS] testGraphSolveMultiAnchorAndSidecarRoundTrip (customObjectSpanX=\(String(format: "%.3f", spanX)))")
}

@main
enum VideoMotionTrackingRegressionMain {
    static func main() {
        testStructABISizeParity()
        testCoordinateMapperAll8TransformsAndCoreImage()
        testSourcePixelZoomPolicy()
        testGraphSolveMultiAnchorAndSidecarRoundTrip()
        print("ALL VideoMotionTracking Swift + C++20 Bridge REGRESSIONS PASSED!")
    }
}
