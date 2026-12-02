import Foundation
import CoreGraphics
import CoreVideo
import QuartzCore
import simd

/// 2x2 matrix helper for Kalman filter covariance, process noise, and gain operations.
struct Mat2: Sendable {
    var m00: Double
    var m01: Double
    var m10: Double
    var m11: Double

    static let zero = Mat2(m00: 0, m01: 0, m10: 0, m11: 0)
    static let identity = Mat2(m00: 1, m01: 0, m10: 0, m11: 1)

    static func diagonal(_ s: Double) -> Mat2 {
        Mat2(m00: s, m01: 0, m10: 0, m11: s)
    }

    var determinant: Double {
        m00 * m11 - m01 * m10
    }

    var inverse: Mat2? {
        let det = determinant
        guard det.isFinite, abs(det) > 1e-12 else { return nil }
        let inv = 1.0 / det
        return Mat2(
            m00: m11 * inv,
            m01: -m01 * inv,
            m10: -m10 * inv,
            m11: m00 * inv
        )
    }

    static func + (lhs: Mat2, rhs: Mat2) -> Mat2 {
        Mat2(m00: lhs.m00 + rhs.m00, m01: lhs.m01 + rhs.m01,
             m10: lhs.m10 + rhs.m10, m11: lhs.m11 + rhs.m11)
    }

    static func - (lhs: Mat2, rhs: Mat2) -> Mat2 {
        Mat2(m00: lhs.m00 - rhs.m00, m01: lhs.m01 - rhs.m01,
             m10: lhs.m10 - rhs.m10, m11: lhs.m11 - rhs.m11)
    }

    static func * (lhs: Mat2, rhs: Double) -> Mat2 {
        Mat2(m00: lhs.m00 * rhs, m01: lhs.m01 * rhs,
             m10: lhs.m10 * rhs, m11: lhs.m11 * rhs)
    }

    static func * (lhs: Mat2, rhs: Mat2) -> Mat2 {
        Mat2(
            m00: lhs.m00 * rhs.m00 + lhs.m01 * rhs.m10,
            m01: lhs.m00 * rhs.m01 + lhs.m01 * rhs.m11,
            m10: lhs.m10 * rhs.m00 + lhs.m11 * rhs.m10,
            m11: lhs.m10 * rhs.m01 + lhs.m11 * rhs.m11
        )
    }

    static func * (lhs: Mat2, rhs: SIMD2<Double>) -> SIMD2<Double> {
        SIMD2<Double>(
            lhs.m00 * rhs.x + lhs.m01 * rhs.y,
            lhs.m10 * rhs.x + lhs.m11 * rhs.y
        )
    }

    var transposed: Mat2 {
        Mat2(m00: m00, m01: m10, m10: m01, m11: m11)
    }

    var symmetrized: Mat2 {
        let off = 0.5 * (m01 + m10)
        return Mat2(m00: m00, m01: off, m10: off, m11: m11)
    }
}

/// Unified probabilistic observation gate for spatial bearing tracking.
/// Uses Mahalanobis distance based on innovation covariance S = P + R (NSA Kalman)
/// instead of ad-hoc heuristic thresholds or artificial delay latches.
enum TrackingObservationGate {
    static func accepts(isInFront: Bool, residual: CGFloat,
                        maximumJump: CGFloat, evidence: TrackingOpticalEvidence) -> Bool {
        if evidence == .reidentified { return residual.isFinite }
        if evidence == .confirmedContinuation { return residual.isFinite }
        guard isInFront, residual.isFinite else { return false }
        let limit = min(max(0.008, maximumJump), evidence == .geometryContinuation ? 0.012 : 0.020)
        return residual <= limit
    }

    static func accepts(isInFront: Bool, residual: CGFloat,
                        mahalanobisSq: Double, gateThreshold: Double = 16.0,
                        evidence: TrackingOpticalEvidence) -> Bool {
        if evidence == .reidentified { return residual.isFinite }
        guard isInFront, residual.isFinite else { return false }
        if evidence == .confirmedContinuation {
            // Multi-frame confirmed continuation is specifically responsible for resolving
            // large parallax or post-blur bearing offsets without letting single-frame jumps in.
            return residual <= 0.48 && (mahalanobisSq <= max(gateThreshold, 225.0) || residual <= 0.42)
        }
        if residual > 0.30 { return false }
        let effectiveGate = evidence == .verifiedContinuation ? max(gateThreshold, 64.0) : gateThreshold
        return mahalanobisSq <= effectiveGate
    }
}

/// Local tangent plane Error-State Kalman Filter (ESKF) on S^2 sphere.
/// Represents target world bearing r (||r|| = 1) and angular velocity omega (rad/s).
/// Uses handheld-calibrated Adaptive-NIS process noise, gyro motion-blur + evidence-quality
/// measurement noise R, Huber robust weighting, and numerically exact 4x4 Joseph covariance update.
final class SpatialTangentKalmanFilter: @unchecked Sendable {
    private(set) var bearing: SIMD3<Double>
    private(set) var tangentE1: SIMD3<Double>
    private(set) var tangentE2: SIMD3<Double>
    private(set) var angularVelocity: SIMD2<Double>
    private(set) var motionActivity: Double = 0.0

    private var pThetaTheta: Mat2
    private var pThetaOmega: Mat2
    private var pOmegaOmega: Mat2
    private var smoothedInnovation: SIMD2<Double> = .zero
    private var smoothedInnovationMag: Double = 0.0
    private var coherentRejectionCount: Int = 0
    private var rejectedDirectionEMA: SIMD2<Double> = .zero

    private(set) var lastTimestamp: TimeInterval
    private var lastVerifiedRay: SIMD3<Double>?
    private var lastVerifiedTimestamp: TimeInterval = -Double.infinity

    var covarianceDiagnostics: (pTT00: Double, pTT11: Double, pTTDet: Double, pOO00: Double, pOO11: Double, pOODet: Double) {
        (pThetaTheta.m00, pThetaTheta.m11, pThetaTheta.determinant, pOmegaOmega.m00, pOmegaOmega.m11, pOmegaOmega.determinant)
    }

    init(initialBearing: SIMD3<Double>, timestamp: TimeInterval) {
        let len = simd_length(initialBearing)
        let normalized = (initialBearing.x.isFinite && initialBearing.y.isFinite && initialBearing.z.isFinite && len.isFinite && len > 1e-6) ?
            simd_normalize(initialBearing) : SIMD3<Double>(0, 0, -1)
        self.bearing = normalized
        let basis = Self.constructTangentBasis(for: normalized)
        self.tangentE1 = basis.0
        self.tangentE2 = basis.1
        self.angularVelocity = .zero
        self.motionActivity = 0.0
        self.smoothedInnovation = .zero
        self.smoothedInnovationMag = 0.0

        self.pThetaTheta = Mat2.diagonal(0.00016)
        self.pThetaOmega = Mat2.zero
        self.pOmegaOmega = Mat2.diagonal(0.06)
        self.lastTimestamp = timestamp.isFinite ? timestamp : 0
        self.lastVerifiedRay = normalized
        self.lastVerifiedTimestamp = self.lastTimestamp
    }

    static func constructTangentBasis(for ray: SIMD3<Double>) -> (SIMD3<Double>, SIMD3<Double>) {
        let up = abs(ray.y) < 0.9 ? SIMD3<Double>(0, 1, 0) : SIMD3<Double>(1, 0, 0)
        let unnormalizedE1 = up - simd_dot(up, ray) * ray
        let lenE1 = simd_length(unnormalizedE1)
        let e1 = lenE1 > 1e-6 ? unnormalizedE1 / lenE1 : SIMD3<Double>(1, 0, 0)
        let e2 = simd_cross(ray, e1)
        return (e1, e2)
    }

    func predict(to timestamp: TimeInterval, isDynamicScene: Bool = false) {
        guard timestamp.isFinite, lastTimestamp.isFinite else { return }
        let rawDt = timestamp - lastTimestamp
        guard rawDt > 0 else { return }
        let dt = min(0.25, max(0.0005, rawDt))
        lastTimestamp = timestamp

        if rawDt > 0.5 {
            angularVelocity = .zero
            smoothedInnovation = .zero
            smoothedInnovationMag = 0.0
            motionActivity = 0.0
            coherentRejectionCount = 0
            rejectedDirectionEMA = .zero
            // Scale post-absence angular uncertainty with how long the target was off-screen
            // (0.006 rad^2 ~ 4.4 deg at 0.5s up to 0.025 rad^2 ~ 9.1 deg after 5s absence)
            // so real close-range parallax on return unlocks smoothly on the first frame.
            let absenceVar = min(0.025, 0.006 + 0.004 * min(4.0, rawDt - 0.5))
            pThetaTheta = pThetaTheta + Mat2.diagonal(absenceVar)
            pOmegaOmega = Mat2.diagonal(0.25)
            return
        }

        // Handheld damping: fast angular-velocity decay while steady so noise never wobbles,
        // relaxing smoothly when coherent subject motion or close-range parallax is active.
        let baseDamping = isDynamicScene ? 2.0 : 4.8
        let dampingRate = baseDamping * (1.0 - 0.72 * motionActivity)
        let damping = exp(-dampingRate * dt)
        angularVelocity *= damping

        let deltaTheta = angularVelocity * dt
        let angle = hypot(deltaTheta.x, deltaTheta.y)
        if angle > 1e-9 {
            let uTangent = (tangentE1 * deltaTheta.x + tangentE2 * deltaTheta.y) / angle
            let newBearing = simd_normalize(bearing * cos(angle) + uTangent * sin(angle))
            updateTangentFrame(newBearing: newBearing)
        }

        // Adaptive Innovation-Scaled Q:
        // - Steady handheld target (motionActivity ~ 0): tight Q crushes Vision box breathing & noise
        // - Moving subject / tabletop lateral parallax (motionActivity -> 1): Q opens within 1-2 frames
        //   so the reticle stays tightly glued to the physical object without rubbery lag.
        let actSq = motionActivity * motionActivity
        let qaBase = isDynamicScene ? 0.045 : 0.0045
        let qa = qaBase * (1.0 + 260.0 * actSq)
        let dt2 = dt * dt
        let dt3 = dt2 * dt
        let qTransBase = isDynamicScene ? 0.000045 : 0.000011
        let qTrans = qTransBase * (1.0 + 120.0 * actSq) * dt
        let qThetaTheta = Mat2.diagonal(dt3 / 3.0 * qa + qTrans)
        let qThetaOmega = Mat2.diagonal(dt2 / 2.0 * qa)
        let qOmegaOmega = Mat2.diagonal(dt * qa)

        let pTT = pThetaTheta + (pThetaOmega + pThetaOmega.transposed) * dt + pOmegaOmega * dt2 + qThetaTheta
        let pTO = pThetaOmega + pOmegaOmega * dt + qThetaOmega
        let pOO = pOmegaOmega + qOmegaOmega

        pThetaTheta = pTT.symmetrized
        pThetaOmega = pTO
        pOmegaOmega = pOO.symmetrized
    }

    /// Read-only short-horizon bearing lead compensation from `lastTimestamp` to `targetTimestamp`.
    /// Only activates during confirmed coherent subject motion (never extrapolates stationary noise).
    func predictedBearing(at targetTimestamp: TimeInterval, isDynamicScene: Bool) -> SIMD3<Double> {
        guard targetTimestamp.isFinite, lastTimestamp.isFinite else { return bearing }
        let rawDt = min(0.055, targetTimestamp - lastTimestamp)
        guard rawDt > 1e-4 else { return bearing }
        let speed = hypot(angularVelocity.x, angularVelocity.y)
        let minActivity = isDynamicScene ? 0.28 : 0.35
        guard motionActivity > minActivity, speed > 0.06 else { return bearing }
        let leadGain = min(1.0, (motionActivity - minActivity) / 0.45) * 0.65
        let deltaTheta = angularVelocity * (rawDt * leadGain)
        let angle = hypot(deltaTheta.x, deltaTheta.y)
        guard angle > 1e-9 else { return bearing }
        let clampedAngle = min(angle, 0.014)
        let uTangent = (tangentE1 * deltaTheta.x + tangentE2 * deltaTheta.y) / angle
        return simd_normalize(bearing * cos(clampedAngle) + uTangent * sin(clampedAngle))
    }

    private func updateTangentFrame(newBearing: SIMD3<Double>) {
        let unnormalizedE1 = tangentE1 - simd_dot(tangentE1, newBearing) * newBearing
        let lenE1 = simd_length(unnormalizedE1)
        let newE1: SIMD3<Double>
        if lenE1 > 1e-6 {
            newE1 = unnormalizedE1 / lenE1
        } else {
            newE1 = Self.constructTangentBasis(for: newBearing).0
        }
        let newE2 = simd_cross(newBearing, newE1)

        let omega3D = tangentE1 * angularVelocity.x + tangentE2 * angularVelocity.y
        angularVelocity = SIMD2<Double>(simd_dot(omega3D, newE1), simd_dot(omega3D, newE2))

        let smooth3D = tangentE1 * smoothedInnovation.x + tangentE2 * smoothedInnovation.y
        smoothedInnovation = SIMD2<Double>(simd_dot(smooth3D, newE1), simd_dot(smooth3D, newE2))

        bearing = newBearing
        tangentE1 = newE1
        tangentE2 = newE2
    }

    func noteRejectedInnovation() {
        motionActivity *= 0.85
    }

    func noteRejectedInnovation(
        innovation y: SIMD2<Double>,
        evidence: TrackingOpticalEvidence,
        isFlowReliable: Bool
    ) {
        coherentRejectionCount += 1
        let yNorm = hypot(y.x, y.y)
        var dirConsistency = 0.0
        if yNorm > 1e-6 {
            let yUnit = y / yNorm
            if coherentRejectionCount == 1 {
                rejectedDirectionEMA = yUnit
            } else {
                let emaNorm = hypot(rejectedDirectionEMA.x, rejectedDirectionEMA.y)
                if emaNorm > 1e-6 {
                    dirConsistency = yUnit.x * (rejectedDirectionEMA.x / emaNorm) +
                                     yUnit.y * (rejectedDirectionEMA.y / emaNorm)
                }
                rejectedDirectionEMA = rejectedDirectionEMA * 0.60 + yUnit * 0.40
            }
        }
        // Keep 1-2 frame background glitches 100% locked out without inflating covariance.
        guard coherentRejectionCount >= 3 else {
            motionActivity *= 0.85
            return
        }
        // 3+ mutually coherent rejections backed by appearance verification or reliable flow
        // indicate genuine parallax/gyro offset -> smoothly inflate P to break Kalman deadlock.
        let backedByAppearance = (evidence == .verifiedContinuation || evidence == .confirmedContinuation)
        if dirConsistency >= 0.85 && (backedByAppearance || (isFlowReliable && coherentRejectionCount >= 4)) {
            let stepVar = backedByAppearance ? 0.0040 : 0.0022
            if pThetaTheta.m00 < 0.045 && pThetaTheta.m11 < 0.045 {
                pThetaTheta = (pThetaTheta + Mat2.diagonal(stepVar)).symmetrized
            }
            motionActivity = max(motionActivity, 0.50)
        } else {
            motionActivity *= 0.85
        }
    }

    func evaluateInnovation(
        observedRay: SIMD3<Double>,
        confidence: Double,
        focalScale: Double
    ) -> (Double, SIMD2<Double>, Mat2)? {
        guard let eval = evaluateInnovationWithVariance(
            observedRay: observedRay,
            confidence: confidence,
            focalScale: focalScale,
            gyroSpeed: 0.0,
            isFlowReliable: true
        ) else { return nil }
        return (eval.mahalanobisSq, eval.innovation, eval.sInv)
    }

    func evaluateInnovationWithVariance(
        observedRay: SIMD3<Double>,
        confidence: Double,
        focalScale: Double,
        gyroSpeed: Double,
        isFlowReliable: Bool
    ) -> (mahalanobisSq: Double, innovation: SIMD2<Double>, sInv: Mat2, measVariance: Double)? {
        let len = simd_length(observedRay)
        guard observedRay.x.isFinite, observedRay.y.isFinite, observedRay.z.isFinite, len.isFinite, len > 1e-6 else { return nil }
        let obsNorm = simd_normalize(observedRay)
        let dotProduct = simd_dot(bearing, obsNorm)
        guard dotProduct > -0.2 else { return nil }

        let crossProd = simd_cross(bearing, obsNorm)
        let angle = atan2(simd_length(crossProd), dotProduct)
        let tangentVec = obsNorm - dotProduct * bearing
        let lenTangent = simd_length(tangentVec)
        let innovation3D = lenTangent > 1e-9 ? tangentVec * (angle / lenTangent) : SIMD3<Double>.zero

        let y = SIMD2<Double>(simd_dot(innovation3D, tangentE1), simd_dot(innovation3D, tangentE2))

        // Handheld measurement noise model R:
        // 1. Sub-pixel constellation PatchFlow (0.0050 rad/f) vs noisy raw Vision box fallback (0.0115 rad/f).
        // 2. Rolling-shutter & motion-blur variance inflation proportional to live gyroscope speed so
        //    blurred camera frames during fast shake cannot pull the 3D anchor off the subject.
        let safeConf = min(1.0, max(0.20, confidence))
        let safeFocal = max(0.5, focalScale.isFinite ? focalScale : 1.0)
        let safeGyro = max(0.0, gyroSpeed.isFinite ? gyroSpeed : 0.0)
        let baseSigma = (isFlowReliable ? 0.0050 : 0.0115) / safeFocal
        let blurSigma = (0.0105 * safeGyro) / safeFocal
        let confScale = 1.0 + 1.15 * (1.0 - safeConf)
        let measSigma = hypot(baseSigma * confScale, blurSigma)
        let measVar = measSigma * measSigma
        let rMat = Mat2.diagonal(measVar)

        let sMat = (pThetaTheta + rMat).symmetrized
        guard let sInv = sMat.inverse else { return nil }

        let sInvY = sInv * y
        let mahalanobisSq = y.x * sInvY.x + y.y * sInvY.y
        guard mahalanobisSq.isFinite, mahalanobisSq >= 0 else { return nil }
        return (mahalanobisSq, y, sInv, measVar)
    }

    func update(innovation y: SIMD2<Double>, sInv: Mat2) {
        let approxR = max(1e-6, 0.0050 * 0.0050)
        update(innovation: y, sInv: sInv, measVariance: approxR, focalScale: 1.0, isFlowReliable: true)
    }

    func update(
        innovation y: SIMD2<Double>,
        sInv: Mat2,
        measVariance: Double,
        focalScale: Double,
        isFlowReliable: Bool
    ) {
        let safeFocal = max(0.5, focalScale.isFinite ? focalScale : 1.0)
        let safeMeasVar = max(1e-8, measVariance.isFinite ? measVariance : (0.0050 * 0.0050))
        let measSigma = sqrt(safeMeasVar)
        let innovationNorm = hypot(y.x, y.y)

        coherentRejectionCount = 0
        rejectedDirectionEMA = .zero

        // 2D Directional Alignment Coherence motion detector:
        // Zero-mean 2D Rayleigh noise averages to ||smVec|| / smMag ~ 0.44, whereas genuine
        // subject motion or close-range tabletop parallax aligns near ~0.88-0.96. Driving Q_a
        // via directional coherence keeps static noise rock-solid while preserving full (theta, omega)
        // velocity coupling in the Joseph covariance update.
        smoothedInnovation = smoothedInnovation * 0.65 + y * 0.35
        smoothedInnovationMag = smoothedInnovationMag * 0.65 + innovationNorm * 0.35
        let smNorm = hypot(smoothedInnovation.x, smoothedInnovation.y)
        let dirAlign = smNorm / max(1e-6, smoothedInnovationMag)
        // Normalize coherence magnitude against capped base flow sigma so gyro blur inflation
        // in R still attenuates single blurred frames without starving motionActivity during arm-arc pans.
        let baseFlowSigma = (isFlowReliable ? 0.0050 : 0.0115) / safeFocal
        let cohSigma = min(measSigma, baseFlowSigma * 1.35)
        let cohRatio = smNorm / max(1e-6, cohSigma)
        let dirGate = max(0.0, min(1.0, (dirAlign - 0.58) / 0.32))
        let magGate = max(0.0, min(1.0, (cohRatio - 0.65) / 1.20))
        let targetAct = dirGate * magGate
        if targetAct > motionActivity {
            motionActivity = 0.35 * motionActivity + 0.65 * targetAct
        } else {
            motionActivity = 0.84 * motionActivity + 0.16 * targetAct
        }

        // Huber robust weighting: smoothly attenuates 2.4-4 sigma glitches without breaking covariance P
        let rBase = Mat2.diagonal(safeMeasVar)
        let sCheck = (pThetaTheta + rBase).symmetrized
        let sCheckInv = sCheck.inverse ?? sInv
        let sCheckY = sCheckInv * y
        let mSq = max(0.0, y.x * sCheckY.x + y.y * sCheckY.y)
        let mDist = sqrt(mSq)
        let huberC = 2.4
        let rInfl = mDist > huberC ? (mDist / huberC) : 1.0
        let rEff = Mat2.diagonal(safeMeasVar * rInfl * rInfl)
        let sEff = (pThetaTheta + rEff).symmetrized
        guard let sInvEff = sEff.inverse else { return }

        let kTheta = pThetaTheta * sInvEff
        let kOmega = pThetaOmega.transposed * sInvEff

        let deltaThetaCorr = kTheta * y
        let deltaOmegaCorr = kOmega * y

        let corrAngle = hypot(deltaThetaCorr.x, deltaThetaCorr.y)
        if corrAngle > 1e-12 {
            let maxCorrAngle = 0.045
            let effectiveCorr = min(corrAngle, maxCorrAngle)
            let ratio = effectiveCorr / corrAngle
            let effectiveDelta = deltaThetaCorr * ratio
            let uCorr = (tangentE1 * effectiveDelta.x + tangentE2 * effectiveDelta.y) / effectiveCorr
            let newBearing = simd_normalize(bearing * cos(effectiveCorr) + uCorr * sin(effectiveCorr))
            updateTangentFrame(newBearing: newBearing)
        }

        // Velocity update gated by directional coherence & deadband so stationary jitter injects ~0 angular velocity
        let deadband = max(1e-5, 0.0032 / safeFocal)
        let normRatio = innovationNorm / deadband
        let velocityWeight = min(1.0, normRatio * normRatio) * (0.10 + 0.90 * motionActivity)
        angularVelocity += deltaOmegaCorr * velocityWeight
        let speed = hypot(angularVelocity.x, angularVelocity.y)
        let maxHandheldAngularSpeed = 2.2
        if speed > maxHandheldAngularSpeed {
            angularVelocity *= (maxHandheldAngularSpeed / speed)
        }

        // Numerically exact 4x4 Joseph covariance update: P+ = (I - KH) P- (I - KH)^T + K R_eff K^T
        // Guarantees symmetric positive-definiteness across thousands of frames even under Huber inflation.
        let aMat = Mat2.identity - kTheta
        let pTT = aMat * pThetaTheta * aMat.transposed + kTheta * rEff * kTheta.transposed
        let pTO = aMat * pThetaOmega - aMat * pThetaTheta * kOmega.transposed + kTheta * rEff * kOmega.transposed
        let pOO = pOmegaOmega - kOmega * pThetaOmega - pThetaOmega.transposed * kOmega.transposed
            + kOmega * (pThetaTheta + rEff) * kOmega.transposed

        pThetaTheta = pTT.symmetrized
        pThetaOmega = pTO
        pOmegaOmega = pOO.symmetrized

        pThetaTheta.m00 = max(1e-8, pThetaTheta.m00)
        pThetaTheta.m11 = max(1e-8, pThetaTheta.m11)
        pOmegaOmega.m00 = max(1e-6, pOmegaOmega.m00)
        pOmegaOmega.m11 = max(1e-6, pOmegaOmega.m11)

        lastVerifiedRay = bearing
        lastVerifiedTimestamp = lastTimestamp
    }

    func reidentify(observedRay: SIMD3<Double>, timestamp: TimeInterval) {
        let obsNorm = simd_normalize(observedRay)
        bearing = obsNorm
        let basis = Self.constructTangentBasis(for: obsNorm)
        tangentE1 = basis.0
        tangentE2 = basis.1
        angularVelocity = .zero
        smoothedInnovation = .zero
        smoothedInnovationMag = 0.0
        motionActivity = 0.0
        coherentRejectionCount = 0
        rejectedDirectionEMA = .zero

        pThetaTheta = Mat2.diagonal(0.00016)
        pThetaOmega = Mat2.zero
        pOmegaOmega = Mat2.diagonal(0.04)

        lastTimestamp = timestamp
        lastVerifiedRay = obsNorm
        lastVerifiedTimestamp = timestamp
    }
}

/// Limits ONLY changes to the world bearing. Device rotation is applied later,
/// unfiltered, so the reticle cannot trail the optical centre during a pan.
enum TrackingBearingSlew {
    static func advance(from: SIMD3<Double>, to: SIMD3<Double>,
                        maxAngle: Double) -> SIMD3<Double> {
        let delta = simd_quatd(from: from, to: to)
        let angle = abs(delta.angle)
        guard angle > maxAngle, angle > 1e-9 else { return to }
        let fraction = max(0, maxAngle) / angle
        let identity = simd_quatd(angle: 0, axis: SIMD3<Double>(0, 1, 0))
        return simd_normalize(simd_slerp(identity, delta, fraction).act(from))
    }
}

/// A persistent world bearing, NOT a metric 3D position. Pure rotation is
/// observable from CoreMotion; translation is corrected while Vision sees the
/// target. Off-screen translation requires a separate 6DoF/depth provider.
public final class SpatialTrackingEngine: @unchecked Sendable {
    public static let shared = SpatialTrackingEngine()
    private let lock = NSRecursiveLock()
    private var subscription: UUID?
    private var motionEpoch: UInt64 = 0
    private var watchdog: DispatchSourceTimer?
    private var history: [TrackingMotionSample] = []
    private var worldRay: SIMD3<Double>?
    private var displayWorldRay: SIMD3<Double>?
    private var lastDisplayTime = -Double.infinity
    private var presentationIsRecovering = false
    private var displayStabilizer = NTCHandheldDisplayStabilizer()
    private var kalmanFilter: SpatialTangentKalmanFilter?
    private var subjectWorldRay: SIMD3<Double>?
    private var guideFromSubject: simd_quatd?
    private var pendingPin: (CGPoint, TimeInterval, TrackingCalibration)?
    private var cameraFOV: Double = CompositionTuning.defaultCameraFOVWide
    private var calibration = TrackingCalibration.fallback(fovLongDegrees: CompositionTuning.defaultCameraFOVWide)
    private var lastFrameTime = -Double.infinity
    private var zoom = 1.0
    private var active = false
    private var generation: UInt64 = 0
    private var lastAccepted = -Double.infinity
    private var lastVerified = -Double.infinity
    private var lastProcessed = -Double.infinity
    private var pinTime = -Double.infinity
    private var lastSyncWarningTime: TimeInterval = 0
    private var confidence = 0.0
    private var lowTexture = false
    private var scene: DetectedSceneType = .general
    private var street = false
    private var jump: CGFloat = 0.15
    private var threshold = 0.20
    private var estimated = CGPoint(x: 0.5, y: 0.5)
    private var callback: ((CGPoint, Double, TrackingQuality) -> Void)?
    private var pendingOutput: (CGPoint, Double, TrackingQuality, UInt64)?
    private var deliveryScheduled = false

    public init() {
        ntc_display_stabilizer_reset(&displayStabilizer)
    }
    deinit {
        watchdog?.cancel()
        if let subscription { DeviceMotionService.shared.unsubscribe(subscription) }
    }

    public var isTrackingActive: Bool { lock.withLock { active } }
    public var activeSceneType: DetectedSceneType {
        get { lock.withLock { scene } }
        set { lock.withLock { scene = newValue } }
    }
    public var isStreetMode: Bool {
        get { lock.withLock { street } }
        set { lock.withLock { street = newValue } }
    }
    public var maxObservationJump: CGFloat {
        get { lock.withLock { jump } }
        set { lock.withLock { if newValue.isFinite { jump = max(0.01, newValue) } } }
    }
    public var opticalAcceptThreshold: Double {
        get { lock.withLock { threshold } }
        set { lock.withLock { if newValue.isFinite { threshold = min(1, max(0, newValue)) } } }
    }
    public var onSpatialTargetUpdated: ((CGPoint, Double, TrackingQuality) -> Void)? {
        get { lock.withLock { callback } }
        set { lock.withLock { callback = newValue } }
    }
    // Internal acknowledgement: UI/capture must not treat a rejected frame as a lock.
    var lastAcceptedOpticalTimestamp: TimeInterval { lock.withLock { lastAccepted } }

    public var currentEstimatedScreenPoint: CGPoint { lock.withLock { estimated } }
    public var currentBufferAspect: CGFloat { lock.withLock { CGFloat(calibration.aspect) } }
    public var currentDisplayZoom: Double { lock.withLock { zoom } }
    public var currentCameraFOV: Double { lock.withLock { cameraFOV } }

    public func updateCameraFieldOfView(_ fovDegrees: Double) {
        guard fovDegrees.isFinite, fovDegrees > 0 else { return }
        lock.withLock {
            cameraFOV = fovDegrees
            if !lastFrameTime.isFinite {
                calibration = .fallback(fovLongDegrees: cameraFOV, zoom: zoom, aspect: calibration.aspect)
            }
        }
    }

    public func setLowTextureFlag(_ value: Bool) { lock.withLock { lowTexture = value } }

    /// Warm up before pinning so the pose at the selected image PTS exists.
    public func prepare() {
        lock.withLock {
            guard subscription == nil else { return }
            motionEpoch &+= 1
            let epoch = motionEpoch
            subscription = DeviceMotionService.shared.subscribe { [weak self] sample in self?.receive(sample, epoch: epoch) }
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                self.lock.withLock { self.publish() }
            }
            watchdog = timer
            timer.resume()
        }
    }

    public func lockAnchor(at screenPoint: CGPoint, zoom: CGFloat = 1.0) {
        lockAnchor(at: screenPoint, zoom: zoom, timestamp: CACurrentMediaTime())
    }

    public func lockAnchor(at screenPoint: CGPoint, zoom: CGFloat, timestamp: TimeInterval,
                           calibration pinCalibration: TrackingCalibration? = nil,
                           pinnedWorldRay: SIMD3<Double>? = nil,
                           trackedSubjectRay: SIMD3<Double>? = nil) {
        guard screenPoint.x.isFinite, screenPoint.y.isFinite, timestamp.isFinite else { return }
        if let pinnedWorldRay {
            let length = simd_length(pinnedWorldRay)
            guard pinnedWorldRay.x.isFinite, pinnedWorldRay.y.isFinite,
                  pinnedWorldRay.z.isFinite, length.isFinite, length > 1e-6 else { return }
        }
        prepare()
        lock.withLock {
            generation &+= 1; active = true
            updateZoomFactor(zoom)
            pinTime = timestamp
            if let pinnedWorldRay {
                let normRay = simd_normalize(pinnedWorldRay)
                worldRay = normRay
                if let trackedSubjectRay {
                    let length = simd_length(trackedSubjectRay)
                    subjectWorldRay = length.isFinite && length > 1e-6 ?
                        simd_normalize(trackedSubjectRay) : nil
                    guideFromSubject = subjectWorldRay.map {
                        simd_quatd(from: $0, to: normRay)
                    }
                } else { subjectWorldRay = nil; guideFromSubject = nil }
                pendingPin = nil
                kalmanFilter = SpatialTangentKalmanFilter(initialBearing: subjectWorldRay ?? normRay, timestamp: timestamp)
            } else {
                worldRay = nil
                subjectWorldRay = nil
                guideFromSubject = nil
                kalmanFilter = nil
                pendingPin = (screenPoint, timestamp, pinCalibration ?? calibration)
            }
            // displayWorldRay tracks the physical bearing for bounded recovery slewing;
            // guideFromSubject maps it to the composition guide bearing at projection time.
            displayWorldRay = subjectWorldRay ?? worldRay
            lastDisplayTime = -.infinity
            presentationIsRecovering = false
            ntc_display_stabilizer_reset(&displayStabilizer)
            lastAccepted = -Double.infinity; lastVerified = -.infinity
            lastProcessed = -Double.infinity
            confidence = 0; estimated = screenPoint; pendingOutput = nil
            resolvePin()
            publish()
        }
    }

    public func updateZoomFactor(_ value: CGFloat) {
        guard value.isFinite, value > 0 else { return }
        lock.withLock {
            zoom = Double(value)
            // KVO precedes the image exposed at that zoom. Keep the last image
            // calibration until registerFrame delivers its matching geometry.
            if !lastFrameTime.isFinite {
                calibration = .fallback(fovLongDegrees: cameraFOV, zoom: zoom, aspect: calibration.aspect)
            }
        }
    }

    public func registerFrame(_ frame: TrackingFrameContext) {
        guard frame.calibration.isValid, frame.timestamp.isFinite else { return }
        lock.withLock {
            guard frame.timestamp >= lastFrameTime else { return }
            calibration = frame.calibration; lastFrameTime = frame.timestamp
        }
    }

    private func poseUnlocked(at timestamp: TimeInterval) -> simd_quatd? {
        var qx: Double = 0.0, qy: Double = 0.0, qz: Double = 0.0, qw: Double = 1.0
        if ntc_imu_interpolate_pose(timestamp, &qx, &qy, &qz, &qw) {
            return simd_quatd(ix: qx, iy: qy, iz: qz, r: qw)
        }
        return TrackingGeometry.pose(at: timestamp, in: history)
    }

    public func projection(at timestamp: TimeInterval, calibration k: TrackingCalibration) -> TrackingProjection? {
        lock.withLock {
            guard active, let ray = subjectWorldRay ?? worldRay,
                  let pose = poseUnlocked(at: timestamp) else { return nil }
            return k.project(deviceRay: pose.inverse.act(ray))
        }
    }

    public func guideProjection(at timestamp: TimeInterval, calibration k: TrackingCalibration) -> TrackingProjection? {
        lock.withLock {
            guard active, let ray = worldRay ?? subjectWorldRay,
                  let pose = poseUnlocked(at: timestamp) else { return nil }
            return k.project(deviceRay: pose.inverse.act(ray))
        }
    }

    /// Snapshot the pose while the capture frame is still in the short motion
    /// history. Cloud analysis can return long after that history has expired.
    func pose(at timestamp: TimeInterval) -> simd_quatd? {
        var qx: Double = 0.0, qy: Double = 0.0, qz: Double = 0.0, qw: Double = 1.0
        if ntc_imu_interpolate_pose(timestamp, &qx, &qy, &qz, &qw) {
            return simd_quatd(ix: qx, iy: qy, iz: qz, r: qw)
        }
        return lock.withLock { TrackingGeometry.pose(at: timestamp, in: history) }
    }

    /// Use a fresh motion sample when the exact camera timestamp falls just
    /// outside the interpolation window during camera start or lens switching.
    func latestPose(maxAge: TimeInterval = 0.25) -> simd_quatd? {
        lock.withLock {
            guard maxAge.isFinite, maxAge > 0, let sample = history.last else { return nil }
            let age = CACurrentMediaTime() - sample.timestamp
            guard age >= -0.05, age <= maxAge else { return nil }
            return sample.deviceToWorld
        }
    }

    /// Vận tốc góc tức thời của thiết bị từ cảm biến Gyroscope (rad/s)
    public func currentDeviceAngularSpeed() -> Double {
        let fastSpeed = ntc_imu_current_angular_speed()
        if fastSpeed > 0 {
            return fastSpeed
        }
        return lock.withLock {
            guard history.count >= 2 else { return 0 }
            let s1 = history[history.count - 1]
            let s2 = history[history.count - 2]
            let dt = s1.timestamp - s2.timestamp
            guard dt > 1e-4, dt < 0.15 else { return 0 }
            let dot = max(-1.0, min(1.0, abs(simd_dot(s2.deviceToWorld.vector, s1.deviceToWorld.vector))))
            let angle = 2.0 * acos(dot)
            return angle / dt
        }
    }

    /// Tính lượng dịch chuyển góc (radians) của Gyro giữa timestamp quá khứ và hiện tại (Bù trễ Vision)
    public func angularDisplacementSince(timestamp: TimeInterval) -> Double {
        let fastDisp = ntc_imu_angular_displacement_since(timestamp)
        if fastDisp > 0 {
            return fastDisp
        }
        return lock.withLock {
            guard let pastPose = TrackingGeometry.pose(at: timestamp, in: history),
                  let currentPose = latestPose() ?? history.last?.deviceToWorld else { return 0 }
            let dot = max(-1.0, min(1.0, abs(simd_dot(pastPose.vector, currentPose.vector))))
            return 2.0 * acos(dot)
        }
    }

    private func resolvePin() {
        guard let (point, time, k) = pendingPin else { return }
        // A tap can precede the first CoreMotion callback. Once that callback
        // arrives, its pose is a bounded startup approximation; otherwise the
        // pending pin would remain unresolved and the ring would stay glued to
        // its original screen coordinate until Vision happened to succeed.
        let pose = poseUnlocked(at: time) ?? history.first.flatMap {
            $0.timestamp >= time && $0.timestamp - time <= 0.25 ? $0.deviceToWorld : nil
        }
        guard let pose else { return }
        let ray = pose.act(k.deviceRay(at: point))
        worldRay = ray
        displayWorldRay = ray
        kalmanFilter = SpatialTangentKalmanFilter(initialBearing: ray, timestamp: time)
        pendingPin = nil
    }

    private func receive(_ sample: TrackingMotionSample, epoch: UInt64) {
        lock.withLock {
            guard epoch == motionEpoch else { return }
            let q = sample.deviceToWorld.vector
            let qLength = simd_length(q)
            guard sample.timestamp.isFinite, q.x.isFinite, q.y.isFinite,
                  q.z.isFinite, q.w.isFinite, qLength.isFinite,
                  qLength > 1e-9 else { return }
            guard sample.timestamp > (history.last?.timestamp ?? -Double.infinity) else { return }
            ntc_imu_push_sample(sample.timestamp, q.x, q.y, q.z, q.w)
            history.append(sample)
            if history.count > 640, let oldestAllowed = history.last.map({ $0.timestamp - 3.0 }) {
                var dropCount = 0
                for item in history {
                    if item.timestamp < oldestAllowed {
                        dropCount += 1
                    } else {
                        break
                    }
                }
                if dropCount > 0 {
                    history.removeFirst(dropCount)
                }
            }
            guard active else { return }
            resolvePin()
            publish()
        }
    }

    /// Compatibility entry point. Callers with camera buffers must use the
    /// timestamped overload; an arrival-time observation cannot be de-lagged.
    public func updateWithOpticalDetection(point: CGPoint?, confidence: Double, pixelBuffer: CVPixelBuffer? = nil) {
        let k = lock.withLock { calibration }
        updateWithOpticalDetection(point: point, confidence: confidence,
            frame: TrackingFrameContext(timestamp: CACurrentMediaTime(), calibration: k))
    }

    public func updateWithOpticalDetection(point: CGPoint?, confidence value: Double, frame: TrackingFrameContext) {
        updateWithOpticalDetection(point: point, confidence: value, frame: frame,
                                   evidence: .verifiedContinuation)
    }

    func updateWithOpticalDetection(point: CGPoint?, confidence value: Double,
                                    frame: TrackingFrameContext, evidence: TrackingOpticalEvidence,
                                    isFlowReliable: Bool = true) {
        lock.withLock {
            let age = CACurrentMediaTime() - frame.timestamp
            guard active, frame.timestamp.isFinite, (-0.05...0.75).contains(age),
                  frame.timestamp >= pinTime,
                  frame.timestamp > lastProcessed, frame.calibration.isValid else { return }
            lastProcessed = frame.timestamp
            guard let point, point.x.isFinite, point.y.isFinite,
                  (0...1).contains(point.x), (0...1).contains(point.y), value.isFinite,
                  value >= max(threshold,
                               lowTexture && evidence == .geometryContinuation ? 0.50 : 0.35),
                  let pose = poseUnlocked(at: frame.timestamp) else {
                publish(); return
            }
            let observed = pose.act(frame.calibration.deviceRay(at: point))
            if let ray = subjectWorldRay ?? worldRay {
                let filter = kalmanFilter ?? {
                    let kf = SpatialTangentKalmanFilter(initialBearing: ray, timestamp: frame.timestamp)
                    kalmanFilter = kf
                    return kf
                }()
                let isDynamic = street || scene.isDeformableNature
                let focalScale = max(frame.calibration.fx, frame.calibration.fy)
                let gyroSpeed = currentDeviceAngularSpeed()
                filter.predict(to: frame.timestamp, isDynamicScene: isDynamic)
                let predictedRay = filter.bearing
                let predicted = frame.calibration.project(deviceRay: pose.inverse.act(predictedRay))
                let residual = hypot(point.x - predicted.point.x, point.y - predicted.point.y)
                // Only a separately confirmed re-ID may move the bearing beyond
                // the ordinary continuation gate after parallax or a long absence.
                guard let eval = filter.evaluateInnovationWithVariance(
                    observedRay: observed,
                    confidence: value,
                    focalScale: focalScale,
                    gyroSpeed: gyroSpeed,
                    isFlowReliable: isFlowReliable
                ) else { publish(); return }
                let gateLimit = (isDynamic || filter.motionActivity > 0.30) ? 25.0 : 16.0
                guard TrackingObservationGate.accepts(
                    isInFront: predicted.isInFront,
                    residual: residual,
                    mahalanobisSq: eval.mahalanobisSq,
                    gateThreshold: gateLimit,
                    evidence: evidence
                ) else {
                    filter.noteRejectedInnovation(
                        innovation: eval.innovation,
                        evidence: evidence,
                        isFlowReliable: isFlowReliable
                    )
                    publish(); return
                }
                let corrected: SIMD3<Double>
                if evidence == .reidentified {
                    corrected = observed
                    filter.reidentify(observedRay: observed, timestamp: frame.timestamp)
                } else if evidence == .confirmedContinuation && residual > 0.20 {
                    corrected = observed
                    filter.reidentify(observedRay: observed, timestamp: frame.timestamp)
                } else {
                    filter.update(
                        innovation: eval.innovation,
                        sInv: eval.sInv,
                        measVariance: eval.measVariance,
                        focalScale: focalScale,
                        isFlowReliable: isFlowReliable
                    )
                    let now = CACurrentMediaTime()
                    let blended = filter.predictedBearing(
                        at: now,
                        isDynamicScene: isDynamic
                    )
                    let length = simd_length(blended)
                    guard length.isFinite, length > 1e-9 else { publish(); return }
                    corrected = blended / length
                }
                if subjectWorldRay != nil, let guideFromSubject {
                    // Keep the source-frame angular offset exactly. Incremental
                    // corrections would slowly rotate the guide around the subject.
                    worldRay = guideFromSubject.act(corrected)
                    subjectWorldRay = corrected
                } else {
                    worldRay = corrected
                }
                if evidence == .reidentified || (evidence == .confirmedContinuation && residual > 0.20) {
                    presentationIsRecovering = true
                } else {
                    if presentationIsRecovering && residual <= 0.12 {
                        presentationIsRecovering = false
                    }
                    if displayWorldRay == nil {
                        displayWorldRay = subjectWorldRay ?? worldRay
                    }
                }
            } else {
                // The first timestamped visual fix can initialize if pinning
                // happened before the first CoreMotion sample.
                worldRay = observed; displayWorldRay = observed; pendingPin = nil
                kalmanFilter = SpatialTangentKalmanFilter(initialBearing: observed, timestamp: frame.timestamp)
            }
            lastAccepted = frame.timestamp
            if evidence != .geometryContinuation { lastVerified = frame.timestamp }
            confidence = min(1, value)
            publish()
        }
    }

    private func publish() {
        guard active else { return }
        let now = CACurrentMediaTime()
        var quality: TrackingQuality = .reacquiring
        var outputConfidence = 0.0
        if let reticleRay = subjectWorldRay ?? worldRay, let sample = history.last,
           (-0.05...0.45).contains(now - sample.timestamp) {
            let dt = lastDisplayTime.isFinite ? min(0.05, max(0, now - lastDisplayTime)) : 0
            let focalScale = max(calibration.fx, calibration.fy)
            let slewed: SIMD3<Double>
            if presentationIsRecovering {
                slewed = displayWorldRay.map {
                    TrackingBearingSlew.advance(from: $0, to: reticleRay,
                        maxAngle: 0.90 * dt / focalScale)
                } ?? reticleRay
            } else if let prevDisplay = displayWorldRay, dt > 1e-5 {
                // Stateful 1-Euro geodesic S^2 interpolation across 200Hz IMU ticks via C++
                // (ntc_display_stabilizer_s2_step): converts 30Hz optical corrections into a
                // continuous jitter-free 200Hz world-bearing trajectory without artificial step floors.
                var cOutX: Double = reticleRay.x
                var cOutY: Double = reticleRay.y
                var cOutZ: Double = reticleRay.z
                ntc_display_stabilizer_s2_step(
                    &displayStabilizer,
                    prevDisplay.x, prevDisplay.y, prevDisplay.z,
                    reticleRay.x, reticleRay.y, reticleRay.z,
                    focalScale, dt,
                    &cOutX, &cOutY, &cOutZ
                )
                let candidate = SIMD3<Double>(cOutX, cOutY, cOutZ)
                if candidate.x.isFinite && candidate.y.isFinite && candidate.z.isFinite {
                    slewed = candidate
                } else {
                    let gapAngle = atan2(simd_length(simd_cross(prevDisplay, reticleRay)),
                                         simd_dot(prevDisplay, reticleRay))
                    let normalizedGap = gapAngle * focalScale
                    let cutoffHz = 4.8 + min(65.0, normalizedGap * 220.0)
                    let alpha = 1.0 - exp(-2.0 * .pi * cutoffHz * dt)
                    let smoothStep = max(1e-8, gapAngle * max(0.0, min(1.0, alpha)))
                    slewed = TrackingBearingSlew.advance(from: prevDisplay, to: reticleRay, maxAngle: smoothStep)
                }
            } else {
                slewed = reticleRay
            }
            displayWorldRay = slewed
            lastDisplayTime = now
            let settlingAngle = atan2(simd_length(simd_cross(slewed, reticleRay)),
                                      simd_dot(slewed, reticleRay))
            let settled = settlingAngle * focalScale < 0.008
            if settled { presentationIsRecovering = false }
            let rendered = guideFromSubject?.act(slewed) ?? (worldRay ?? slewed)
            // Project at 200Hz aligned to AVCaptureVideoPreviewLayer display latency (-16ms)
            // through the OIS-matched vector-coherent SO(3) tremor stabilizer (DISPLAY POSE ONLY;
            // raw IMU ring buffer remains 100% unfiltered for exact Vision unprojection).
            let livePreviewTime = sample.timestamp - 0.016
            let rawDisplayPose = self.poseUnlocked(at: livePreviewTime) ?? sample.deviceToWorld
            let rq = rawDisplayPose.vector
            var fqx: Double = rq.x, fqy: Double = rq.y, fqz: Double = rq.z, fqw: Double = rq.w
            ntc_display_stabilizer_filter_pose(
                &displayStabilizer,
                rq.x, rq.y, rq.z, rq.w,
                sample.timestamp,
                &fqx, &fqy, &fqz, &fqw
            )
            let imagePose = (fqx.isFinite && fqy.isFinite && fqz.isFinite && fqw.isFinite)
                ? simd_quatd(ix: fqx, iy: fqy, iz: fqz, r: fqw)
                : rawDisplayPose
            if CompositionTuning.isExperimentLoggingEnabled, lastFrameTime.isFinite {
                let delta = sample.timestamp - lastFrameTime
                if abs(delta) > CompositionTuning.maxFrameToMotionLatency, now - lastSyncWarningTime > 2.0 {
                    lastSyncWarningTime = now
                    CameraLogger.warning("[SYNC] Camera-IMU timestamp delta exceeded threshold: \(String(format: "%.1f", delta * 1000))ms", category: .tracking)
                }
            }
            let projected = calibration.project(deviceRay: imagePose.inverse.act(rendered))
            if projected.point.x.isFinite, projected.point.y.isFinite {
                estimated = projected.point
                let age = now - lastAccepted
                let motionIsCurrent = now - sample.timestamp <= 0.10
                let isVerified = now - lastVerified < 1.0 || age < 0.35
                if projected.isInsideImage && motionIsCurrent && isVerified && age < 0.45 && settled {
                    quality = .locked
                } else {
                    // Optical absence never expires a valid world bearing.
                    // Keep the yellow guide and recover identity in the background.
                    quality = .predicting
                }
                outputConfidence = age < 1.20 ? confidence : min(0.45, confidence * exp(-max(0, age) / 5))
            }
        }
        // No timeout deletes worldRay or appearance. Only explicit stop/re-pin.
        pendingOutput = (estimated, outputConfidence, quality, generation)
        guard !deliveryScheduled else { return }
        deliveryScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let output = self.pendingOutput
            self.pendingOutput = nil; self.deliveryScheduled = false
            let callback = self.callback
            let valid = self.active && output?.3 == self.generation
            self.lock.unlock()
            if valid, let output { callback?(output.0, output.1, output.2) }
        }
    }

    public func stopTracking() {
        lock.withLock {
            generation &+= 1; active = false; worldRay = nil; subjectWorldRay = nil
            guideFromSubject = nil
            displayWorldRay = nil; lastDisplayTime = -.infinity
            presentationIsRecovering = false
            ntc_display_stabilizer_reset(&displayStabilizer)
            kalmanFilter = nil
            pendingPin = nil; pendingOutput = nil
        }
        // Keep the shared pose stream warm for the next selected camera image.
        // suspend() releases it when the camera screen leaves the foreground.
        VisualOdometryEngine.shared.clearReference()
        // Vision owns appearance lifetime on its serial queue. Clearing it here
        // can race the seed of a new session while stopTracking is returning.
    }

    public func suspend() {
        stopTracking()
        ntc_imu_reset()
        let id = lock.withLock { () -> UUID? in
            motionEpoch &+= 1
            watchdog?.cancel(); watchdog = nil
            let id = subscription; subscription = nil; history.removeAll(); return id
        }
        if let id { DeviceMotionService.shared.unsubscribe(id) }
    }
}
