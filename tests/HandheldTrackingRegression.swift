import Foundation
import CoreGraphics
import QuartzCore
import simd

// Minimal compile-time shims ONLY for iOS-only hardware singletons (CoreMotion/Vision)
// so macOS CI compiles and executes the REAL production `SpatialTrackingEngine.swift`,
// `SpatialTangentKalmanFilter`, `TrackingGeometry.swift`, and C++ `NativeTrackingCore.cpp`.
public enum TrackingQuality: Equatable, Sendable {
    case locked
    case predicting
    case reacquiring
}

public enum DetectedSceneType: Equatable, Sendable {
    case general
    case nature
    var isDeformableNature: Bool { self == .nature }
}

enum TrackingOpticalEvidence: Equatable {
    case verifiedContinuation
    case geometryContinuation
    case confirmedContinuation
    case reidentified
}

final class VisualOdometryEngine: @unchecked Sendable {
    static let shared = VisualOdometryEngine()
    func clearReference() {}
}

final class DeviceMotionService: @unchecked Sendable {
    static let shared = DeviceMotionService()
    private let lock = NSLock()
    private var subscribers: [UUID: (TrackingMotionSample) -> Void] = [:]

    func subscribe(_ callback: @escaping (TrackingMotionSample) -> Void) -> UUID {
        let id = UUID()
        lock.lock()
        subscribers[id] = callback
        lock.unlock()
        return id
    }

    func unsubscribe(_ id: UUID) {
        lock.lock()
        subscribers.removeValue(forKey: id)
        lock.unlock()
    }

    func inject(_ sample: TrackingMotionSample) {
        lock.lock()
        let cbs = Array(subscribers.values)
        lock.unlock()
        for cb in cbs { cb(sample) }
    }
}

@main
enum HandheldTrackingRegression {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    static func require(_ condition: Bool, _ message: String) throws {
        if !condition {
            throw Failure(description: message)
        }
    }

    /// Deterministic PRNG (LCG + Box-Muller) for 100% reproducible Gaussian noise.
    struct DeterministicRNG {
        var state: UInt64
        init(seed: UInt64) { self.state = seed }
        mutating func nextUniform() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let bits = (state >> 11)
            return Double(bits) / Double(1 << 53)
        }
        mutating func nextNormal() -> Double {
            let u1 = max(1e-12, nextUniform())
            let u2 = nextUniform()
            return sqrt(-2.0 * log(u1)) * cos(2.0 * Double.pi * u2)
        }
    }

    static func rayAngle(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        atan2(simd_length(simd_cross(a, b)), simd_dot(a, b))
    }

    static func main() throws {
        let cam = TrackingCalibration.fallback(zoom: 1.0, aspect: 0.75)
        let focalScale = max(cam.fx, cam.fy)
        let screenW = 390.0

        // =====================================================================
        // T1: Pure Kalman Static Noise Attenuation (Real SpatialTangentKalmanFilter)
        // =====================================================================
        do {
            let trueRay = simd_normalize(SIMD3<Double>(0.08, -0.05, -1.0))
            let truePt = cam.project(deviceRay: trueRay).point
            let filter = SpatialTangentKalmanFilter(initialBearing: trueRay, timestamp: 0.0)
            var rng = DeterministicRNG(seed: 20261202)
            var rawErrSq = 0.0
            var filtErrSq = 0.0
            var n = 0
            for f in 1...300 {
                let t = Double(f) / 30.0
                let nx = rng.nextNormal() * (2.5 / screenW)
                let ny = rng.nextNormal() * (2.5 / screenW)
                let measPt = CGPoint(x: truePt.x + CGFloat(nx), y: truePt.y + CGFloat(ny))
                let obsRay = cam.deviceRay(at: measPt)
                filter.predict(to: t, isDynamicScene: false)
                if let eval = filter.evaluateInnovationWithVariance(
                    observedRay: obsRay,
                    confidence: 0.90,
                    focalScale: focalScale,
                    gyroSpeed: 0.0,
                    isFlowReliable: true
                ), eval.mahalanobisSq <= 16.0 {
                    filter.update(
                        innovation: eval.innovation,
                        sInv: eval.sInv,
                        measVariance: eval.measVariance,
                        focalScale: focalScale,
                        isFlowReliable: true
                    )
                }
                if f > 30 {
                    let rawPtErr = hypot(nx, ny) * screenW
                    let filtPtErr = rayAngle(filter.bearing, trueRay) * cam.fx * screenW
                    rawErrSq += rawPtErr * rawPtErr
                    filtErrSq += filtPtErr * filtPtErr
                    n += 1
                }
            }
            let rawRms = sqrt(rawErrSq / Double(n))
            let filtRms = sqrt(filtErrSq / Double(n))
            let varRatio = (filtRms * filtRms) / max(1e-9, rawRms * rawRms)
            print(String(format: "[T1] Pure Kalman Static Noise: rawRMS=%.2fpt -> kalmanRMS=%.2fpt (varRatio=%.3f)", rawRms, filtRms, varRatio))
            try require(varRatio < 0.45, "Kalman static variance ratio too high: \(varRatio)")
        }

        // =====================================================================
        // T2: Adaptive-NIS Moving Subject (Walk 0.20 rad/s -> Stop) in Normal Mode
        // =====================================================================
        do {
            func subjectRay(at t: Double) -> SIMD3<Double> {
                let ang = t < 0.8 ? 0.0 : (0.20 * min(1.5, t - 0.8))
                return simd_normalize(SIMD3<Double>(0.04 + sin(ang) * 0.9, -0.03, -cos(ang)))
            }
            let filter = SpatialTangentKalmanFilter(initialBearing: subjectRay(at: 0.0), timestamp: 0.0)
            var rng = DeterministicRNG(seed: 777)
            var trackErrSq = 0.0
            var trackN = 0
            var maxPostStopErr = 0.0
            var peakActivity = 0.0
            for f in 1...135 {
                let t = Double(f) / 30.0
                let trueRay = subjectRay(at: t)
                let truePt = cam.project(deviceRay: trueRay).point
                let measPt = CGPoint(
                    x: truePt.x + CGFloat(rng.nextNormal() * (2.2 / screenW)),
                    y: truePt.y + CGFloat(rng.nextNormal() * (2.2 / screenW))
                )
                let obsRay = cam.deviceRay(at: measPt)
                filter.predict(to: t, isDynamicScene: false)
                if let eval = filter.evaluateInnovationWithVariance(
                    observedRay: obsRay,
                    confidence: 0.90,
                    focalScale: focalScale,
                    gyroSpeed: 0.0,
                    isFlowReliable: true
                ), eval.mahalanobisSq <= (filter.motionActivity > 0.30 ? 25.0 : 16.0) {
                    filter.update(
                        innovation: eval.innovation,
                        sInv: eval.sInv,
                        measVariance: eval.measVariance,
                        focalScale: focalScale,
                        isFlowReliable: true
                    )
                }
                peakActivity = max(peakActivity, filter.motionActivity)
                let errPt = rayAngle(filter.bearing, trueRay) * cam.fx * screenW
                if t >= 1.2 && t <= 2.3 {
                    trackErrSq += errPt * errPt
                    trackN += 1
                }
                if t >= 2.7 {
                    maxPostStopErr = max(maxPostStopErr, errPt)
                }
            }
            let trackRms = sqrt(trackErrSq / Double(max(1, trackN)))
            print(String(format: "[T2] Adaptive-NIS Moving Subject: peakAct=%.2f trackRMS=%.2fpt postStopMax=%.2fpt", peakActivity, trackRms, maxPostStopErr))
            try require(peakActivity > 0.45, "Adaptive motionActivity failed to wake up on real target motion: \(peakActivity)")
            try require(trackRms < 6.5, "Moving subject tracking RMSE too high: \(trackRms)")
            try require(maxPostStopErr < 5.0, "Post-stop overshoot/settle error too high: \(maxPostStopErr)")
        }

        // =====================================================================
        // T3: Gyro Motion-Blur & Raw-Box Fallback R Inflation
        // =====================================================================
        do {
            let trueRay = simd_normalize(SIMD3<Double>(0.0, 0.0, -1.0))
            let filter = SpatialTangentKalmanFilter(initialBearing: trueRay, timestamp: 0.0)
            // Warm up to steady covariance
            for f in 1...40 {
                let t = Double(f) / 30.0
                filter.predict(to: t, isDynamicScene: false)
                if let eval = filter.evaluateInnovationWithVariance(
                    observedRay: trueRay, confidence: 0.90, focalScale: focalScale,
                    gyroSpeed: 0.0, isFlowReliable: true
                ) {
                    filter.update(innovation: eval.innovation, sInv: eval.sInv,
                                  measVariance: eval.measVariance, focalScale: focalScale,
                                  isFlowReliable: true)
                }
            }
            // Inject a 0.04 rad motion-blurred raw box frame during 2.0 rad/s whip-pan shake
            let blurredRay = simd_normalize(SIMD3<Double>(sin(0.04), 0.0, -cos(0.04)))
            filter.predict(to: 41.0 / 30.0, isDynamicScene: false)
            if let eval = filter.evaluateInnovationWithVariance(
                observedRay: blurredRay, confidence: 0.72, focalScale: focalScale,
                gyroSpeed: 2.0, isFlowReliable: false
            ), eval.mahalanobisSq <= 16.0 {
                filter.update(innovation: eval.innovation, sInv: eval.sInv,
                              measVariance: eval.measVariance, focalScale: focalScale,
                              isFlowReliable: false)
            }
            let pullRatio = rayAngle(filter.bearing, trueRay) / 0.04
            print(String(format: "[T3] Gyro Blur + Raw Box R Inflation: single-frame pull=%.1f%%", pullRatio * 100.0))
            try require(pullRatio < 0.15, "Motion-blurred raw box frame pulled anchor too strongly: \(pullRatio)")
        }

        // =====================================================================
        // T4: Outlier 2-Frame Background Hijack Rejection
        // =====================================================================
        do {
            let trueRay = simd_normalize(SIMD3<Double>(0.0, 0.0, -1.0))
            let hijackRay = simd_normalize(SIMD3<Double>(0.18, -0.10, -1.0))
            let filter = SpatialTangentKalmanFilter(initialBearing: trueRay, timestamp: 0.0)
            var maxSpuriousPt = 0.0
            for f in 1...60 {
                let t = Double(f) / 30.0
                let obs = (f == 30 || f == 31) ? hijackRay : trueRay
                filter.predict(to: t, isDynamicScene: false)
                if let eval = filter.evaluateInnovationWithVariance(
                    observedRay: obs, confidence: 0.92, focalScale: focalScale,
                    gyroSpeed: 0.1, isFlowReliable: true
                ), eval.mahalanobisSq <= 16.0 {
                    filter.update(innovation: eval.innovation, sInv: eval.sInv,
                                  measVariance: eval.measVariance, focalScale: focalScale,
                                  isFlowReliable: true)
                } else {
                    filter.noteRejectedInnovation()
                }
                maxSpuriousPt = max(maxSpuriousPt, rayAngle(filter.bearing, trueRay) * cam.fx * screenW)
            }
            print(String(format: "[T4] 2-Frame Hijack Outlier Rejection: maxSpuriousPull=%.3fpt", maxSpuriousPt))
            try require(maxSpuriousPt < 0.5, "Outlier box hijack pulled anchor: \(maxSpuriousPt)pt")
        }

        // =====================================================================
        // T5: 500-Frame Exact Joseph Covariance Positive-Definiteness & Stability
        // =====================================================================
        do {
            let filter = SpatialTangentKalmanFilter(initialBearing: SIMD3<Double>(0, 0, -1), timestamp: 0.0)
            var rng = DeterministicRNG(seed: 9999)
            for f in 1...500 {
                let t = Double(f) / 30.0
                let phase = sin(t * 1.4) * 0.12
                let noisyRay = simd_normalize(SIMD3<Double>(
                    phase + rng.nextNormal() * 0.008,
                    rng.nextNormal() * 0.008,
                    -1.0
                ))
                filter.predict(to: t, isDynamicScene: (f % 100) < 50)
                if let eval = filter.evaluateInnovationWithVariance(
                    observedRay: noisyRay, confidence: 0.85, focalScale: focalScale,
                    gyroSpeed: abs(cos(t)) * 0.8, isFlowReliable: (f % 5 != 0)
                ), eval.mahalanobisSq <= 25.0 {
                    filter.update(innovation: eval.innovation, sInv: eval.sInv,
                                  measVariance: eval.measVariance, focalScale: focalScale,
                                  isFlowReliable: (f % 5 != 0))
                }
                let diag = filter.covarianceDiagnostics
                try require(diag.pTT00.isFinite && diag.pTT11.isFinite && diag.pTTDet > 0, "pThetaTheta lost SPD at frame \(f)")
                try require(diag.pOO00.isFinite && diag.pOO11.isFinite && diag.pOODet > 0, "pOmegaOmega lost SPD at frame \(f)")
                try require(diag.pTT00 < 0.05 && diag.pOO00 < 5.0, "Covariance diverged at frame \(f): pTT=\(diag.pTT00) pOO=\(diag.pOO00)")
            }
            let dEnd = filter.covarianceDiagnostics
            print(String(format: "[T5] 500-Frame Joseph SPD Check: pTT=%.2e det=%.2e | pOO=%.2e det=%.2e", dEnd.pTT00, dEnd.pTTDet, dEnd.pOO00, dEnd.pOODet))
        }

        // =====================================================================
        // T6 & T7: Real C++ NTCHandheldDisplayStabilizer Tremor & 360-deg Pan
        // =====================================================================
        do {
            var stab = NTCHandheldDisplayStabilizer()
            ntc_display_stabilizer_reset(&stab)
            let dt = 0.005
            let amp = 0.40 * Double.pi / 180.0
            var rawSq = 0.0, filtSq = 0.0
            var count = 0
            for i in 0..<600 {
                let t = Double(i) * dt
                let yaw = amp * (0.60 * sin(2 * .pi * 7.5 * t) + 0.40 * sin(2 * .pi * 11.2 * t))
                let q = simd_quatd(angle: yaw, axis: SIMD3<Double>(0, 1, 0))
                let v = q.vector
                var fx = 0.0, fy = 0.0, fz = 0.0, fw = 1.0
                ntc_display_stabilizer_filter_pose(&stab, v.x, v.y, v.z, v.w, t, &fx, &fy, &fz, &fw)
                if i >= 100 {
                    let rawA = 2.0 * acos(min(1.0, abs(v.w)))
                    let filtA = 2.0 * acos(min(1.0, abs(fw)))
                    rawSq += rawA * rawA
                    filtSq += filtA * filtA
                    count += 1
                }
            }
            let rawRmsPt = sqrt(rawSq / Double(count)) * cam.fx * screenW
            let filtRmsPt = sqrt(filtSq / Double(count)) * cam.fx * screenW
            let dropPct = (1.0 - filtRmsPt / max(1e-9, rawRmsPt)) * 100.0
            print(String(format: "[T6] C++ SO(3) Handheld Tremor Filter: raw=%.2fpt -> filt=%.2fpt (-%.1f%%)", rawRmsPt, filtRmsPt, dropPct))
            try require(dropPct > 70.0, "SO(3) tremor suppression too weak: \(dropPct)%")

            ntc_display_stabilizer_reset(&stab)
            var maxPanLagDeg = 0.0
            for i in 0..<400 {
                let t = Double(i) * dt
                let qBase = simd_quatd(angle: Double.pi * t, axis: SIMD3<Double>(0, 1, 0))
                let sign: Double = (i % 2 == 0) ? 1.0 : -1.0
                let v = qBase.vector * sign
                var fx = 0.0, fy = 0.0, fz = 0.0, fw = 1.0
                ntc_display_stabilizer_filter_pose(&stab, v.x, v.y, v.z, v.w, t, &fx, &fy, &fz, &fw)
                if i >= 25 {
                    let dot = min(1.0, abs(fx * v.x + fy * v.y + fz * v.z + fw * v.w))
                    let lagDeg = (2.0 * acos(dot)) * 180.0 / Double.pi
                    maxPanLagDeg = max(maxPanLagDeg, lagDeg)
                }
            }
            print(String(format: "[T7] C++ SO(3) 360-deg Fast Pan (180 deg/s + -q flips): maxLag=%.3f deg", maxPanLagDeg))
            try require(maxPanLagDeg < 0.70, "Fast pan lag too high: \(maxPanLagDeg) deg")

            // T7b: Careful slow aiming (4 deg/s) must stay tightly glued (< 1.1pt lag)
            ntc_display_stabilizer_reset(&stab)
            var maxSlowAimLagPt = 0.0
            let slowAimSpeed = 4.0 * Double.pi / 180.0
            for i in 0..<400 {
                let t = Double(i) * dt
                let q = simd_quatd(angle: slowAimSpeed * t, axis: SIMD3<Double>(0, 1, 0))
                let v = q.vector
                var fx = 0.0, fy = 0.0, fz = 0.0, fw = 1.0
                ntc_display_stabilizer_filter_pose(&stab, v.x, v.y, v.z, v.w, t, &fx, &fy, &fz, &fw)
                if i >= 60 {
                    let dot = min(1.0, abs(fx * v.x + fy * v.y + fz * v.z + fw * v.w))
                    let lagPt = (2.0 * acos(dot)) * cam.fx * screenW
                    maxSlowAimLagPt = max(maxSlowAimLagPt, lagPt)
                }
            }
            print(String(format: "[T7b] C++ SO(3) Careful Aiming (4 deg/s): maxLag=%.2fpt (limit < 1.10pt)", maxSlowAimLagPt))
            try require(maxSlowAimLagPt < 1.10, "Slow aiming lag too loose: \(maxSlowAimLagPt)pt")
        }

        // =====================================================================
        // T9: Close-Range Tabletop Lateral Parallax (3.4 deg over 0.5s, 0 gyro)
        // =====================================================================
        do {
            let initRay = simd_normalize(SIMD3<Double>(0.0, 0.0, -1.0))
            let filter = SpatialTangentKalmanFilter(initialBearing: initRay, timestamp: 0.0)
            var rng = DeterministicRNG(seed: 4242)
            var stab = NTCHandheldDisplayStabilizer()
            ntc_display_stabilizer_reset(&stab)
            var dispRay = initRay
            var errSq = 0.0
            var peakErr = 0.0
            var cnt = 0
            for f in 1...100 {
                let t = Double(f) / 30.0
                let ang = f < 30 ? 0.0 : (3.4 * Double.pi / 180.0) * min(1.0, Double(f - 30) / 15.0)
                let trueRay = simd_normalize(SIMD3<Double>(sin(ang), 0.0, -cos(ang)))
                let truePt = cam.project(deviceRay: trueRay).point
                let measPt = CGPoint(
                    x: truePt.x + CGFloat(rng.nextNormal() * (1.5 / screenW)),
                    y: truePt.y + CGFloat(rng.nextNormal() * (1.5 / screenW))
                )
                let obsRay = cam.deviceRay(at: measPt)
                filter.predict(to: t, isDynamicScene: false)
                if let eval = filter.evaluateInnovationWithVariance(
                    observedRay: obsRay, confidence: 0.90, focalScale: focalScale,
                    gyroSpeed: 0.0, isFlowReliable: true
                ), eval.mahalanobisSq <= (filter.motionActivity > 0.30 ? 25.0 : 16.0) {
                    filter.update(innovation: eval.innovation, sInv: eval.sInv,
                                  measVariance: eval.measVariance, focalScale: focalScale,
                                  isFlowReliable: true)
                }
                for _ in 0..<6 {
                    var nx = filter.bearing.x, ny = filter.bearing.y, nz = filter.bearing.z
                    ntc_display_stabilizer_s2_step(&stab, dispRay.x, dispRay.y, dispRay.z,
                                                   filter.bearing.x, filter.bearing.y, filter.bearing.z,
                                                   focalScale, 0.005, &nx, &ny, &nz)
                    dispRay = SIMD3<Double>(nx, ny, nz)
                }
                if f >= 30 && f <= 55 {
                    let ePt = rayAngle(dispRay, trueRay) * cam.fx * screenW
                    errSq += ePt * ePt
                    peakErr = max(peakErr, ePt)
                    cnt += 1
                }
            }
            let parRms = sqrt(errSq / Double(max(1, cnt)))
            print(String(format: "[T9] Tabletop Lateral Parallax (3.4 deg): rms=%.2fpt peak=%.2fpt", parRms, peakErr))
            try require(parRms < 2.2, "Tabletop lateral parallax tracking too loose: rms=\(parRms)pt")
            try require(peakErr < 4.0, "Tabletop lateral parallax peak lag too high: \(peakErr)pt")
        }

        // =====================================================================
        // T8: C1 Cushioned Magnetic Well Peak Slope <= 1.25x & Strict Monotonicity
        // =====================================================================
        do {
            let outerR = 36.0
            func well(_ r: Double) -> Double {
                if r >= outerR { return r }
                let u = max(0.0, min(1.0, r / outerR))
                let o = 1.0 - u
                return r * (1.0 - 0.65 * o * o)
            }
            var maxSlope = 0.0
            var minSlope = Double.infinity
            let dr = 0.05
            var r = 0.0
            while r < 40.0 {
                let slope = (well(r + dr) - well(r)) / dr
                maxSlope = max(maxSlope, slope)
                minSlope = min(minSlope, slope)
                r += dr
            }
            print(String(format: "[T8] Cushioned Magnetic Well: minSlope=%.3fx maxSlope=%.3fx (legacy was 2.30x)", minSlope, maxSlope))
            try require(minSlope >= 0.34, "Magnetic well not strictly monotonic: minSlope=\(minSlope)")
            try require(maxSlope <= 1.25, "Magnetic well amplifies tremor too much: maxSlope=\(maxSlope)")
        }

        // =====================================================================
        // T10: Coherent-Rejection Anti-Deadlock (14 deg & 18 deg Post-Blur Parallax)
        // =====================================================================
        do {
            for deg in [14.0, 18.0] {
                let initRay = simd_normalize(SIMD3<Double>(0.0, 0.0, -1.0))
                let filter = SpatialTangentKalmanFilter(initialBearing: initRay, timestamp: 0.0)
                // Converge steady covariance P tightly
                for f in 1...60 {
                    let t = Double(f) / 30.0
                    filter.predict(to: t, isDynamicScene: false)
                    if let eval = filter.evaluateInnovationWithVariance(
                        observedRay: initRay, confidence: 0.90, focalScale: focalScale,
                        gyroSpeed: 0.0, isFlowReliable: true
                    ) {
                        filter.update(innovation: eval.innovation, sInv: eval.sInv,
                                      measVariance: eval.measVariance, focalScale: focalScale,
                                      isFlowReliable: true)
                    }
                }
                let rad = deg * Double.pi / 180.0
                let shiftedRay = simd_normalize(SIMD3<Double>(sin(rad), 0.0, -cos(rad)))
                var acceptedCount = 0
                for f in 68...157 {
                    let t = Double(f) / 30.0
                    filter.predict(to: t, isDynamicScene: false)
                    let pred = cam.project(deviceRay: filter.bearing)
                    let obsPt = cam.project(deviceRay: shiftedRay).point
                    let res = hypot(obsPt.x - pred.point.x, obsPt.y - pred.point.y)
                    let evidence: TrackingOpticalEvidence = res > 0.30 ? .confirmedContinuation : .geometryContinuation
                    if let eval = filter.evaluateInnovationWithVariance(
                        observedRay: shiftedRay, confidence: 0.88, focalScale: focalScale,
                        gyroSpeed: 0.05, isFlowReliable: true
                    ) {
                        let gateLimit = filter.motionActivity > 0.30 ? 25.0 : 16.0
                        if TrackingObservationGate.accepts(
                            isInFront: pred.isInFront, residual: res,
                            mahalanobisSq: eval.mahalanobisSq, gateThreshold: gateLimit,
                            evidence: evidence
                        ) {
                            acceptedCount += 1
                            if evidence == .confirmedContinuation && res > 0.20 {
                                filter.reidentify(observedRay: shiftedRay, timestamp: t)
                            } else {
                                filter.update(innovation: eval.innovation, sInv: eval.sInv,
                                              measVariance: eval.measVariance, focalScale: focalScale,
                                              isFlowReliable: true)
                            }
                        } else {
                            filter.noteRejectedInnovation(
                                innovation: eval.innovation,
                                evidence: evidence,
                                isFlowReliable: true
                            )
                        }
                    }
                }
                let finalErrDeg = rayAngle(filter.bearing, shiftedRay) * 180.0 / Double.pi
                print(String(format: "[T10] Anti-Deadlock %.0f-deg Parallax: accepted=%d/90 finalErr=%.3f deg", deg, acceptedCount, finalErrDeg))
                try require(acceptedCount >= 70, "Kalman deadlocked on \(deg) deg parallax: accepted=\(acceptedCount)/90")
                try require(finalErrDeg < 0.50, "Kalman failed to converge on \(deg) deg parallax: finalErr=\(finalErrDeg) deg")
            }
        }

        // =====================================================================
        // T11: Combined 1.0 rad/s Handheld Pan + 8-deg Arm-Arc Parallax
        // =====================================================================
        do {
            let initRay = simd_normalize(SIMD3<Double>(0.0, 0.0, -1.0))
            let filter = SpatialTangentKalmanFilter(initialBearing: initRay, timestamp: 0.0)
            for f in 1...44 {
                let t = Double(f) / 30.0
                filter.predict(to: t, isDynamicScene: false)
                if let eval = filter.evaluateInnovationWithVariance(
                    observedRay: initRay, confidence: 0.90, focalScale: focalScale,
                    gyroSpeed: 0.0, isFlowReliable: true
                ) {
                    filter.update(innovation: eval.innovation, sInv: eval.sInv,
                                  measVariance: eval.measVariance, focalScale: focalScale,
                                  isFlowReliable: true)
                }
            }
            var errSq = 0.0
            var peakAct = 0.0
            var count = 0
            for f in 45...74 {
                let t = Double(f) / 30.0
                let ang = (8.0 * Double.pi / 180.0) * min(1.0, Double(f - 45) / 24.0)
                let trueRay = simd_normalize(SIMD3<Double>(sin(ang), 0.0, -cos(ang)))
                filter.predict(to: t, isDynamicScene: false)
                let pred = cam.project(deviceRay: filter.bearing)
                let obsPt = cam.project(deviceRay: trueRay).point
                let res = hypot(obsPt.x - pred.point.x, obsPt.y - pred.point.y)
                if let eval = filter.evaluateInnovationWithVariance(
                    observedRay: trueRay, confidence: 0.88, focalScale: focalScale,
                    gyroSpeed: 1.0, isFlowReliable: true
                ) {
                    let gateLimit = filter.motionActivity > 0.30 ? 25.0 : 16.0
                    if TrackingObservationGate.accepts(
                        isInFront: pred.isInFront, residual: res,
                        mahalanobisSq: eval.mahalanobisSq, gateThreshold: gateLimit,
                        evidence: .geometryContinuation
                    ) {
                        filter.update(innovation: eval.innovation, sInv: eval.sInv,
                                      measVariance: eval.measVariance, focalScale: focalScale,
                                      isFlowReliable: true)
                    } else {
                        filter.noteRejectedInnovation(
                            innovation: eval.innovation,
                            evidence: .geometryContinuation,
                            isFlowReliable: true
                        )
                    }
                }
                peakAct = max(peakAct, filter.motionActivity)
                let errDeg = rayAngle(filter.bearing, trueRay) * 180.0 / Double.pi
                errSq += errDeg * errDeg
                count += 1
            }
            let rmsDeg = sqrt(errSq / Double(max(1, count)))
            print(String(format: "[T11] Combined Pan + 8-deg Arm-Arc Parallax: rms=%.2f deg peakAct=%.2f", rmsDeg, peakAct))
            try require(rmsDeg < 0.75, "Combined pan + parallax RMSE too high: \(rmsDeg) deg")
            try require(peakAct > 0.10, "motionActivity stayed starved under gyro blur R: \(peakAct)")
        }

        // =====================================================================
        // T12: ConfirmedContinuation Gate Accepts 0.36 Residual; Geometry Rejects
        // =====================================================================
        do {
            let confirmedOk = TrackingObservationGate.accepts(
                isInFront: true, residual: 0.36, mahalanobisSq: 500.0, gateThreshold: 16.0,
                evidence: .confirmedContinuation
            )
            let geomBlocked = !TrackingObservationGate.accepts(
                isInFront: true, residual: 0.36, mahalanobisSq: 5.0, gateThreshold: 16.0,
                evidence: .geometryContinuation
            )
            let extremeBlocked = !TrackingObservationGate.accepts(
                isInFront: true, residual: 0.55, mahalanobisSq: 5.0, gateThreshold: 16.0,
                evidence: .confirmedContinuation
            )
            print("[T12] ObservationGate Separation: confirmed(0.36)=\(confirmedOk) geomBlocked=\(geomBlocked) extremeBlocked=\(extremeBlocked)")
            try require(confirmedOk && geomBlocked && extremeBlocked, "TrackingObservationGate separation failed")
        }

        print("=== ALL 11 HANDHELD TRACKING SWIFT+C++ REGRESSIONS PASSED ===")
    }
}
