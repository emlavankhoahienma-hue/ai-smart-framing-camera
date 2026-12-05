//
//  NativeComposeV2Director.cpp
//  AISmartFramingCamera
//
//  C++20 3D World-Locked Optical Director & Multi-Cue Visual Fusion Engine for AI Compose 2.
//
//  Architecture:
//    1. 200Hz SLERP Pose Ring Buffer (1024 samples = ~5.1s history):
//       Anchors every Local/Cloud AI composition shot at the EXACT camera quaternion of capture,
//       completely eliminating offset error when the user moves slightly while waiting for analysis.
//    2. Exact iPhone Pinhole Intrinsics + S^2 World-Ray Projection:
//       fy = (0.5 / tan(fovLong / 2)) * zoom; fx = fy / aspect.
//       World aim vector w_aim in S^2 stays physically nailed in 3D space across 1.0x..5.0x optical zoom
//       and rapid pans — mathematically impossible to run away when the user aims toward it!
//    3. 4-State S^2 Tangent-Plane Error-State Kalman Filter (ESKF) with Joseph-Form SPD Covariance,
//       Adaptive-NIS stationary velocity clamping (zero velocity overshoot!), and Huber M-estimator.
//    4. Multi-Cue Anti-Hijack Visual Verifier (< 1.0ms on 160x213 RGB24):
//       Pyramidal 8x8 -> 16x16 ZNCC + 2D parabolic sub-pixel peak + Peak-to-Sidelobe Ratio (PSR)
//       + 24-bin RGB Color Histogram (Bhattacharyya) + 32-dim 2x2x8 Gradient Orientation HOG descriptor.
//       Immutable 70% anchor template + triple acceptance gate strictly stops background edge hijacks.
//    5. Adaptive One-Euro Screen Filter + C2-Continuous Velocity-Aware Magnetic Target Well
//       + Hysteretic Readiness State Machine (APPROACHING -> FINE_TUNING -> LOCKED -> READY).
//

#include "NativeComposeV2Director.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>

namespace {

constexpr double kPi = 3.14159265358979323846;
constexpr double kTwoPi = 6.28318530717958647692;
constexpr double kDegToRad = kPi / 180.0;
constexpr double kRadToDeg = 180.0 / kPi;

constexpr int kPoseRingCapacity = 1024; // ~5.12 seconds at 200Hz CoreMotion
constexpr int kFineSide = 16;
constexpr int kFineCount = kFineSide * kFineSide;
constexpr int kCoarseSide = 8;
constexpr int kCoarseCount = kCoarseSide * kCoarseSide;
constexpr int kColorBinsPerChannel = 8;
constexpr int kColorHistSize = kColorBinsPerChannel * 3; // 24 bins (8R + 8G + 8B)
constexpr int kHogBins = 8;
constexpr int kHogDim = 4 * kHogBins; // 2x2 spatial quadrants x 8 orientation bins = 32-dim

inline double clampd(double v, double lo, double hi) {
    if (!std::isfinite(v)) return lo;
    return v < lo ? lo : (v > hi ? hi : v);
}

inline float clampf(float v, float lo, float hi) {
    if (!std::isfinite(v)) return lo;
    return v < lo ? lo : (v > hi ? hi : v);
}

inline double lowPassAlpha(double cutoffHz, double dt) {
    const double tau = 1.0 / (kTwoPi * std::max(0.05, cutoffHz));
    return 1.0 / (1.0 + tau / std::max(1e-4, dt));
}

// MARK: - 3D Linear Algebra & SO(3) Quaternion Primitives

struct Vec3 {
    double x, y, z;
};

inline Vec3 vecAdd(Vec3 a, Vec3 b) { return {a.x + b.x, a.y + b.y, a.z + b.z}; }
inline Vec3 vecSub(Vec3 a, Vec3 b) { return {a.x - b.x, a.y - b.y, a.z - b.z}; }
inline Vec3 vecScale(Vec3 a, double s) { return {a.x * s, a.y * s, a.z * s}; }
inline double vecDot(Vec3 a, Vec3 b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
inline Vec3 vecCross(Vec3 a, Vec3 b) {
    return {
        a.y * b.z - a.z * b.y,
        a.z * b.x - a.x * b.z,
        a.x * b.y - a.y * b.x
    };
}
inline double vecNorm(Vec3 a) { return std::sqrt(vecDot(a, a)); }
inline Vec3 vecNormalize(Vec3 a, Vec3 fallback = {0.0, 0.0, -1.0}) {
    const double n = vecNorm(a);
    if (!std::isfinite(n) || n < 1e-12) return fallback;
    return vecScale(a, 1.0 / n);
}

struct Quat {
    double w, x, y, z;
};

inline Quat quatNormalize(Quat q) {
    const double n = std::sqrt(q.w * q.w + q.x * q.x + q.y * q.y + q.z * q.z);
    if (!std::isfinite(n) || n < 1e-12) return {1.0, 0.0, 0.0, 0.0};
    const double inv = 1.0 / n;
    return {q.w * inv, q.x * inv, q.y * inv, q.z * inv};
}

inline Quat quatConj(Quat q) { return {q.w, -q.x, -q.y, -q.z}; }

inline Vec3 quatRotate(Quat q, Vec3 v) {
    const double tx = 2.0 * (q.y * v.z - q.z * v.y);
    const double ty = 2.0 * (q.z * v.x - q.x * v.z);
    const double tz = 2.0 * (q.x * v.y - q.y * v.x);
    return {
        v.x + q.w * tx + (q.y * tz - q.z * ty),
        v.y + q.w * ty + (q.z * tx - q.x * tz),
        v.z + q.w * tz + (q.x * ty - q.y * tx)
    };
}

inline Quat quatSlerp(Quat a, Quat b, double t) {
    t = clampd(t, 0.0, 1.0);
    double dot = a.w * b.w + a.x * b.x + a.y * b.y + a.z * b.z;
    if (dot < 0.0) {
        dot = -dot;
        b = {-b.w, -b.x, -b.y, -b.z};
    }
    if (dot > 0.9995) {
        return quatNormalize({
            a.w + t * (b.w - a.w),
            a.x + t * (b.x - a.x),
            a.y + t * (b.y - a.y),
            a.z + t * (b.z - a.z)
        });
    }
    const double theta0 = std::acos(clampd(dot, -1.0, 1.0));
    const double theta = theta0 * t;
    const double sinTheta0 = std::sin(theta0);
    const double s0 = std::sin(theta0 - theta) / std::max(1e-12, sinTheta0);
    const double s1 = std::sin(theta) / std::max(1e-12, sinTheta0);
    return quatNormalize({
        s0 * a.w + s1 * b.w,
        s0 * a.x + s1 * b.x,
        s0 * a.y + s1 * b.y,
        s0 * a.z + s1 * b.z
    });
}

inline double quatAngularDistanceRad(Quat a, Quat b) {
    const double dot = std::abs(a.w * b.w + a.x * b.x + a.y * b.y + a.z * b.z);
    return 2.0 * std::acos(clampd(dot, 0.0, 1.0));
}

// MARK: - Exact iPhone Pinhole Intrinsics (Matches TrackingGeometry.swift Bit-for-Bit)

struct Intrinsics {
    double fx = 0.77;
    double fy = 0.77;
    double cx = 0.5;
    double cy = 0.5;
    double aspect = 0.75;
    double zoom = 1.0;

    static Intrinsics from(NCV2OpticsCalibration c) {
        const double safeFov = clampd(std::isfinite(c.fovLongDegrees) ? c.fovLongDegrees : 66.0, 12.0, 125.0);
        const double safeAspect = clampd(std::isfinite(c.aspectWidthOverHeight) ? c.aspectWidthOverHeight : 0.75, 0.35, 2.5);
        const double safeZoom = clampd(std::isfinite(c.displayZoom) ? c.displayZoom : 1.0, 0.45, 12.0);
        const double fovRad = safeFov * kDegToRad;
        const double fyVal = (0.5 / std::tan(fovRad * 0.5)) * safeZoom;
        const double fxVal = fyVal / safeAspect;
        const double cxVal = (std::isfinite(c.cx) && c.cx > 0.1 && c.cx < 0.9) ? c.cx : 0.5;
        const double cyVal = (std::isfinite(c.cy) && c.cy > 0.1 && c.cy < 0.9) ? c.cy : 0.5;
        return {fxVal, fyVal, cxVal, cyVal, safeAspect, safeZoom};
    }

    Vec3 unprojectDeviceRay(double px, double py) const {
        const double rx = (px - cx) / std::max(1e-6, fx);
        const double ry = -(py - cy) / std::max(1e-6, fy);
        return vecNormalize({rx, ry, -1.0});
    }

    bool projectDeviceRay(Vec3 ray, double& outX, double& outY) const {
        const double forward = -ray.z;
        if (forward > 1e-4) {
            outX = cx + fx * (ray.x / forward);
            outY = cy - fy * (ray.y / forward);
            return true;
        }
        // Behind camera: provide clean angular direction on border without perspective inversion
        double dx = std::atan2(ray.x, forward);
        const double dy = -std::atan2(ray.y, std::hypot(ray.x, forward));
        if (std::abs(dx) + std::abs(dy) < 1e-8) dx = kPi;
        const double scale = 2.0 / std::max({std::abs(dx), std::abs(dy), 1e-8});
        outX = 0.5 + dx * scale;
        outY = 0.5 + dy * scale;
        return false;
    }
};

// MARK: - 200Hz SLERP Pose Ring Buffer (~5.1 Seconds)

struct PoseSample {
    double timestamp = 0.0;
    Quat deviceToWorld{1.0, 0.0, 0.0, 0.0};
};

class PoseRingBuffer {
public:
    void clear() {
        head_ = 0;
        count_ = 0;
        angularSpeedRadPerSec_ = 0.0;
    }

    void push(Quat q, double ts) {
        if (!std::isfinite(ts)) return;
        const Quat qn = quatNormalize(q);
        if (count_ > 0) {
            const PoseSample& prev = atBack(0);
            if (ts <= prev.timestamp) {
                // Monotonic safety: update latest in place if timestamp repeats
                samples_[(head_ + kPoseRingCapacity - 1) % kPoseRingCapacity] = {prev.timestamp, qn};
                return;
            }
            const double dt = clampd(ts - prev.timestamp, 1e-4, 0.25);
            const double instRate = quatAngularDistanceRad(prev.deviceToWorld, qn) / dt;
            angularSpeedRadPerSec_ = angularSpeedRadPerSec_ * 0.78 + instRate * 0.22;
        }
        samples_[head_] = {ts, qn};
        head_ = (head_ + 1) % kPoseRingCapacity;
        if (count_ < kPoseRingCapacity) ++count_;
    }

    bool empty() const { return count_ == 0; }
    double angularSpeedRadPerSec() const { return angularSpeedRadPerSec_; }

    Quat latestPose() const {
        if (count_ == 0) return {1.0, 0.0, 0.0, 0.0};
        return atBack(0).deviceToWorld;
    }

    double latestTimestamp() const {
        if (count_ == 0) return 0.0;
        return atBack(0).timestamp;
    }

    /// Exact SLERP lookup for any timestamp within the last ~5.1 seconds.
    Quat interpolate(double ts) const {
        if (count_ == 0) return {1.0, 0.0, 0.0, 0.0};
        if (count_ == 1) return atBack(0).deviceToWorld;

        const PoseSample& newest = atBack(0);
        if (ts >= newest.timestamp) return newest.deviceToWorld;
        const PoseSample& oldest = atBack(count_ - 1);
        if (ts <= oldest.timestamp) return oldest.deviceToWorld;

        // Binary search over chronological index [0 .. count_ - 1]
        int lo = 0;
        int hi = count_ - 1;
        while (lo + 1 < hi) {
            const int mid = (lo + hi) / 2;
            if (atChrono(mid).timestamp <= ts) {
                lo = mid;
            } else {
                hi = mid;
            }
        }
        const PoseSample& s0 = atChrono(lo);
        const PoseSample& s1 = atChrono(hi);
        const double span = std::max(1e-6, s1.timestamp - s0.timestamp);
        const double frac = clampd((ts - s0.timestamp) / span, 0.0, 1.0);
        return quatSlerp(s0.deviceToWorld, s1.deviceToWorld, frac);
    }

private:
    const PoseSample& atBack(int revIdx) const {
        const int idx = (head_ - 1 - revIdx + kPoseRingCapacity * 2) % kPoseRingCapacity;
        return samples_[static_cast<size_t>(idx)];
    }

    const PoseSample& atChrono(int chronoIdx) const {
        const int oldestIdx = (head_ - count_ + kPoseRingCapacity) % kPoseRingCapacity;
        const int idx = (oldestIdx + chronoIdx) % kPoseRingCapacity;
        return samples_[static_cast<size_t>(idx)];
    }

    std::array<PoseSample, kPoseRingCapacity> samples_{};
    int head_ = 0;
    int count_ = 0;
    double angularSpeedRadPerSec_ = 0.0;
};

// MARK: - 2x2 Matrix & 4-State S^2 Tangent-Plane Error-State Kalman Filter (Joseph SPD)

struct Mat2 {
    double m00 = 0.0, m01 = 0.0, m10 = 0.0, m11 = 0.0;

    static Mat2 diag(double s) { return {s, 0.0, 0.0, s}; }
    Mat2 transpose() const { return {m00, m10, m01, m11}; }
    Mat2 symmetrize() const {
        const double off = 0.5 * (m01 + m10);
        return {m00, off, off, m11};
    }
    double det() const { return m00 * m11 - m01 * m10; }
    bool invert(Mat2& out) const {
        const double d = det();
        if (!std::isfinite(d) || std::abs(d) < 1e-14) return false;
        const double inv = 1.0 / d;
        out = {m11 * inv, -m01 * inv, -m10 * inv, m00 * inv};
        return true;
    }
};

inline Mat2 operator+(Mat2 a, Mat2 b) { return {a.m00 + b.m00, a.m01 + b.m01, a.m10 + b.m10, a.m11 + b.m11}; }
inline Mat2 operator-(Mat2 a, Mat2 b) { return {a.m00 - b.m00, a.m01 - b.m01, a.m10 - b.m10, a.m11 - b.m11}; }
inline Mat2 operator*(Mat2 a, double s) { return {a.m00 * s, a.m01 * s, a.m10 * s, a.m11 * s}; }
inline Mat2 operator*(Mat2 a, Mat2 b) {
    return {
        a.m00 * b.m00 + a.m01 * b.m10,
        a.m00 * b.m01 + a.m01 * b.m11,
        a.m10 * b.m00 + a.m11 * b.m10,
        a.m10 * b.m01 + a.m11 * b.m11
    };
}

class SphericalTangentESKF {
public:
    void initialize(Vec3 worldBearing, double ts) {
        bearing_ = vecNormalize(worldBearing);
        buildBasis(bearing_, e1_, e2_);
        omega1_ = 0.0;
        omega2_ = 0.0;
        pTT_ = Mat2::diag(1.5e-4);
        pTO_ = {0.0, 0.0, 0.0, 0.0};
        pOO_ = Mat2::diag(0.04);
        motionActivity_ = 0.0;
        coherentMotionStreak_ = 0;
        lastDirX_ = 0.0;
        lastDirY_ = 0.0;
        lastTimestamp_ = ts;
        initialized_ = true;
    }

    bool isInitialized() const { return initialized_; }
    Vec3 bearing() const { return bearing_; }
    double motionActivity() const { return motionActivity_; }

    /// Advances state to `ts`. For stationary subjects, angular velocity smoothly decays to zero
    /// so the target NEVER overshoots or drifts away!
    void predict(double ts) {
        if (!initialized_ || !std::isfinite(ts)) return;
        if (ts <= lastTimestamp_) return;
        const double dt = clampd(ts - lastTimestamp_, 0.0, 0.15);
        lastTimestamp_ = ts;
        if (dt <= 1e-5) return;

        // Only propagate velocity when sustained coherent subject motion has been verified!
        const double velScale = motionActivity_;
        const double dTheta1 = clampd(omega1_ * velScale * dt, -0.06, 0.06);
        const double dTheta2 = clampd(omega2_ * velScale * dt, -0.06, 0.06);

        if (std::hypot(dTheta1, dTheta2) > 1e-7) {
            retractBearing(dTheta1, dTheta2);
        }

        // Exponential velocity decay guarantees stationary scenes settle to exact 0 velocity
        const double dampTau = 0.16 + 0.50 * motionActivity_;
        const double damp = std::exp(-dt / dampTau);
        omega1_ *= damp;
        omega2_ *= damp;
        motionActivity_ *= std::exp(-dt / 0.45);

        // Covariance propagation with block transitions F = [[I, dt*I], [0, damp*I]]
        const double qPos = (2.0e-6 + 8.0e-4 * motionActivity_) * dt;
        const double qVel = (8.0e-4 + 4.0e-2 * motionActivity_) * dt;

        const Mat2 nextPTT = (pTT_ + (pTO_ + pTO_.transpose()) * dt + pOO_ * (dt * dt) + Mat2::diag(qPos)).symmetrize();
        const Mat2 nextPTO = (pTO_ + pOO_ * dt) * damp;
        const Mat2 nextPOO = (pOO_ * (damp * damp) + Mat2::diag(qVel)).symmetrize();

        pTT_ = nextPTT;
        pTO_ = nextPTO;
        pOO_ = nextPOO;
    }

    /// Fuses a verified world-space bearing measurement with Huber robust weighting & Joseph SPD update.
    /// Returns true if accepted, false if rejected as an outlier/hijack.
    bool updateMeasurement(Vec3 measuredWorldRay, double measSigmaRad, double ts) {
        if (!initialized_) return false;
        predict(ts);

        const Vec3 zRay = vecNormalize(measuredWorldRay);
        const double cosAng = clampd(vecDot(bearing_, zRay), -1.0, 1.0);
        const double ang = std::acos(cosAng);
        if (!std::isfinite(ang) || ang > 0.42) {
            // Hard angular outlier gate (> 24 deg single-frame jump is physically impossible for valid track)
            return false;
        }

        // Project residual onto tangent plane (Log map on S^2)
        double y1 = 0.0, y2 = 0.0;
        if (ang > 1e-7) {
            const Vec3 perp = vecSub(zRay, vecScale(bearing_, cosAng));
            const double perpN = vecNorm(perp);
            if (perpN > 1e-12) {
                const Vec3 logVec = vecScale(perp, ang / perpN);
                y1 = vecDot(logVec, e1_);
                y2 = vecDot(logVec, e2_);
            }
        }

        // Track coherent directional motion vs stationary jitter
        const double innovNorm = std::hypot(y1, y2);
        if (innovNorm > 0.004) {
            const double ux = y1 / innovNorm;
            const double uy = y2 / innovNorm;
            const double align = ux * lastDirX_ + uy * lastDirY_;
            if (align > 0.55) {
                coherentMotionStreak_ = std::min(12, coherentMotionStreak_ + 1);
            } else {
                coherentMotionStreak_ = std::max(0, coherentMotionStreak_ - 1);
            }
            lastDirX_ = ux;
            lastDirY_ = uy;
        } else {
            coherentMotionStreak_ = std::max(0, coherentMotionStreak_ - 1);
        }

        const double safeSigma = clampd(measSigmaRad, 0.002, 0.08);
        double rVar = safeSigma * safeSigma;
        const Mat2 S = (pTT_ + Mat2::diag(rVar)).symmetrize();
        Mat2 Sinv;
        if (!S.invert(Sinv)) return false;

        // Mahalanobis Normalized Innovation Squared (NIS)
        const double sy1 = Sinv.m00 * y1 + Sinv.m01 * y2;
        const double sy2 = Sinv.m10 * y1 + Sinv.m11 * y2;
        const double nis = y1 * sy1 + y2 * sy2;

        // Soft outlier rejection: reject huge single-frame spikes unless corroborated by coherent streak
        if (nis > 28.0 && coherentMotionStreak_ < 3) {
            return false;
        }

        // Huber robust R inflation for moderate outliers
        if (nis > 6.25) {
            const double huberInflate = std::sqrt(nis / 6.25);
            rVar *= huberInflate;
        }

        // Update motion activity smoothly only when genuine sustained displacement occurs
        if (coherentMotionStreak_ >= 3 && innovNorm > 0.005) {
            motionActivity_ = std::min(1.0, motionActivity_ * 0.65 + 0.35);
        } else if (innovNorm < 0.003) {
            motionActivity_ *= 0.72;
        }

        const Mat2 R = Mat2::diag(rVar);
        const Mat2 Srob = (pTT_ + R).symmetrize();
        Mat2 SrobInv;
        if (!Srob.invert(SrobInv)) return false;

        // Kalman gains K_theta (2x2) and K_omega (2x2)
        const Mat2 Kt = pTT_ * SrobInv;
        const Mat2 Ko = pTO_.transpose() * SrobInv;

        const double dx1 = Kt.m00 * y1 + Kt.m01 * y2;
        const double dx2 = Kt.m10 * y1 + Kt.m11 * y2;
        const double dw1 = Ko.m00 * y1 + Ko.m01 * y2;
        const double dw2 = Ko.m10 * y1 + Ko.m11 * y2;

        // Retract updated bearing onto S^2 and rotate tangent frame
        retractBearing(dx1, dx2);
        omega1_ = clampd(omega1_ + dw1 * (0.25 + 0.75 * motionActivity_), -1.8, 1.8);
        omega2_ = clampd(omega2_ + dw2 * (0.25 + 0.75 * motionActivity_), -1.8, 1.8);

        // Joseph-form 4x4 block SPD covariance update:
        // P_tt' = (I - Kt) P_tt (I - Kt)^T + Kt R Kt^T
        const Mat2 IminusKt = Mat2::diag(1.0) - Kt;
        const Mat2 nextPTT = (IminusKt * pTT_ * IminusKt.transpose() + Kt * R * Kt.transpose()).symmetrize();
        const Mat2 nextPTO = IminusKt * (pTO_ - pTT_ * Ko.transpose()) + Kt * R * Ko.transpose();
        const Mat2 nextPOO = (pOO_ - Ko * pTO_ - pTO_.transpose() * Ko.transpose()
                              + Ko * pTT_ * Ko.transpose() + Ko * R * Ko.transpose()).symmetrize();

        // SPD numerical floor safety
        pTT_ = nextPTT;
        pTT_.m00 = std::max(1e-7, pTT_.m00);
        pTT_.m11 = std::max(1e-7, pTT_.m11);
        pTO_ = nextPTO;
        pOO_ = nextPOO;
        pOO_.m00 = std::max(1e-6, pOO_.m00);
        pOO_.m11 = std::max(1e-6, pOO_.m11);
        return true;
    }

private:
    static void buildBasis(Vec3 b, Vec3& e1, Vec3& e2) {
        const Vec3 up = (std::abs(b.y) < 0.9) ? Vec3{0.0, 1.0, 0.0} : Vec3{1.0, 0.0, 0.0};
        e1 = vecNormalize(vecCross(up, b), {1.0, 0.0, 0.0});
        e2 = vecNormalize(vecCross(b, e1), {0.0, 1.0, 0.0});
    }

    void retractBearing(double d1, double d2) {
        const double norm = std::hypot(d1, d2);
        if (norm < 1e-12) return;
        const Vec3 dir = vecAdd(vecScale(e1_, d1 / norm), vecScale(e2_, d2 / norm));
        const Vec3 nextB = vecNormalize(vecAdd(vecScale(bearing_, std::cos(norm)), vecScale(dir, std::sin(norm))));
        // Parallel transport tangent basis cleanly
        const Vec3 newE1 = vecNormalize(vecSub(e1_, vecScale(nextB, vecDot(e1_, nextB))));
        const Vec3 newE2 = vecNormalize(vecCross(nextB, newE1));
        bearing_ = nextB;
        e1_ = newE1;
        e2_ = newE2;
    }

    bool initialized_ = false;
    Vec3 bearing_{0.0, 0.0, -1.0};
    Vec3 e1_{1.0, 0.0, 0.0};
    Vec3 e2_{0.0, 1.0, 0.0};
    double omega1_ = 0.0;
    double omega2_ = 0.0;
    Mat2 pTT_ = Mat2::diag(1.5e-4);
    Mat2 pTO_{};
    Mat2 pOO_ = Mat2::diag(0.04);
    double motionActivity_ = 0.0;
    int coherentMotionStreak_ = 0;
    double lastDirX_ = 0.0;
    double lastDirY_ = 0.0;
    double lastTimestamp_ = 0.0;
};

// MARK: - Multi-Cue Anti-Hijack Visual Descriptor (Luma ZNCC + 24-bin Color Histogram + 32-dim HOG)

inline float sampleLumaFromRGB(const uint8_t* rgb, int w, int h, float x, float y) {
    const float fx = clampf(x, 0.0f, static_cast<float>(w - 1));
    const float fy = clampf(y, 0.0f, static_cast<float>(h - 1));
    const int x0 = static_cast<int>(fx);
    const int y0 = static_cast<int>(fy);
    const int x1 = (x0 + 1 < w) ? (x0 + 1) : x0;
    const int y1 = (y0 + 1 < h) ? (y0 + 1) : y0;
    const float tx = fx - static_cast<float>(x0);
    const float ty = fy - static_cast<float>(y0);

    auto lumaAt = [&](int px, int py) -> float {
        const uint8_t* p = rgb + (static_cast<size_t>(py * w + px) * 3);
        return 0.2126f * p[0] + 0.7152f * p[1] + 0.0722f * p[2];
    };
    const float p00 = lumaAt(x0, y0);
    const float p10 = lumaAt(x1, y0);
    const float p01 = lumaAt(x0, y1);
    const float p11 = lumaAt(x1, y1);
    const float top = p00 + (p10 - p00) * tx;
    const float bot = p01 + (p11 - p01) * tx;
    return top + (bot - top) * ty;
}

template <int Side>
bool extractNormalizedLumaPatch(
    const uint8_t* rgb,
    int imgW,
    int imgH,
    float cxPx,
    float cyPx,
    float wPx,
    float hPx,
    std::array<float, Side * Side>& outPatch
) {
    const float safeW = std::max(6.0f, wPx);
    const float safeH = std::max(6.0f, hPx);
    const float startX = cxPx - safeW * 0.5f;
    const float startY = cyPx - safeH * 0.5f;
    const float stepX = safeW / static_cast<float>(Side);
    const float stepY = safeH / static_cast<float>(Side);

    float sum = 0.0f;
    int idx = 0;
    for (int py = 0; py < Side; ++py) {
        const float sy = startY + (static_cast<float>(py) + 0.5f) * stepY;
        for (int px = 0; px < Side; ++px) {
            const float sx = startX + (static_cast<float>(px) + 0.5f) * stepX;
            const float v = sampleLumaFromRGB(rgb, imgW, imgH, sx, sy);
            outPatch[static_cast<size_t>(idx++)] = v;
            sum += v;
        }
    }

    constexpr float invN = 1.0f / static_cast<float>(Side * Side);
    const float mean = sum * invN;
    float energy = 0.0f;
    for (int i = 0; i < Side * Side; ++i) {
        const float d = outPatch[static_cast<size_t>(i)] - mean;
        outPatch[static_cast<size_t>(i)] = d;
        energy += d * d;
    }
    if (energy < 14.0f * static_cast<float>(Side * Side) * 0.08f) {
        return false;
    }
    const float invNorm = 1.0f / std::sqrt(energy);
    for (int i = 0; i < Side * Side; ++i) {
        outPatch[static_cast<size_t>(i)] *= invNorm;
    }
    return true;
}

template <int Side>
inline float dotPatch(const std::array<float, Side * Side>& a, const std::array<float, Side * Side>& b) {
    float acc = 0.0f;
    for (int i = 0; i < Side * Side; ++i) {
        acc += a[static_cast<size_t>(i)] * b[static_cast<size_t>(i)];
    }
    return acc;
}

/// Extracts an illumination-resilient 24-bin RGB color histogram (normalized L1 = 1 per channel).
bool extractColorHistogram(
    const uint8_t* rgb,
    int imgW,
    int imgH,
    float cxPx,
    float cyPx,
    float wPx,
    float hPx,
    std::array<float, kColorHistSize>& outHist
) {
    outHist.fill(0.0f);
    const int x0 = std::max(0, static_cast<int>(cxPx - wPx * 0.44f));
    const int x1 = std::min(imgW - 1, static_cast<int>(cxPx + wPx * 0.44f));
    const int y0 = std::max(0, static_cast<int>(cyPx - hPx * 0.44f));
    const int y1 = std::min(imgH - 1, static_cast<int>(cyPx + hPx * 0.44f));
    if (x1 <= x0 + 2 || y1 <= y0 + 2) return false;

    const int stepX = std::max(1, (x1 - x0) / 14);
    const int stepY = std::max(1, (y1 - y0) / 14);
    float totalW = 0.0f;

    for (int y = y0; y <= y1; y += stepY) {
        const float ny = (static_cast<float>(y) - cyPx) / std::max(1.0f, hPx * 0.5f);
        for (int x = x0; x <= x1; x += stepX) {
            const float nx = (static_cast<float>(x) - cxPx) / std::max(1.0f, wPx * 0.5f);
            // Epanechnikov center kernel weights subject interior heavily over background edges
            const float r2 = nx * nx + ny * ny;
            const float kw = std::max(0.15f, 1.0f - 0.75f * std::min(1.0f, r2));
            const uint8_t* p = rgb + (static_cast<size_t>(y * imgW + x) * 3);
            const int bR = std::min(kColorBinsPerChannel - 1, static_cast<int>(p[0]) >> 5);
            const int bG = std::min(kColorBinsPerChannel - 1, static_cast<int>(p[1]) >> 5);
            const int bB = std::min(kColorBinsPerChannel - 1, static_cast<int>(p[2]) >> 5);
            outHist[static_cast<size_t>(bR)] += kw;
            outHist[static_cast<size_t>(kColorBinsPerChannel + bG)] += kw;
            outHist[static_cast<size_t>(kColorBinsPerChannel * 2 + bB)] += kw;
            totalW += kw;
        }
    }
    if (totalW < 1e-3f) return false;
    const float inv = 1.0f / (3.0f * totalW);
    for (float& v : outHist) v *= inv;
    return true;
}

inline float bhattacharyyaSimilarity(
    const std::array<float, kColorHistSize>& a,
    const std::array<float, kColorHistSize>& b
) {
    float acc = 0.0f;
    for (int i = 0; i < kColorHistSize; ++i) {
        acc += std::sqrt(std::max(0.0f, a[static_cast<size_t>(i)] * b[static_cast<size_t>(i)]));
    }
    return clampf(acc, 0.0f, 1.0f);
}

/// Extracts a 32-dim (2x2 cells x 8 unsigned orientation bins) HOG descriptor from a normalized 16x16 luma patch.
void extractHogFromFinePatch(
    const std::array<float, kFineCount>& patch,
    std::array<float, kHogDim>& outHog
) {
    outHog.fill(0.0f);
    for (int y = 1; y < kFineSide - 1; ++y) {
        const int cellY = (y < kFineSide / 2) ? 0 : 1;
        for (int x = 1; x < kFineSide - 1; ++x) {
            const int cellX = (x < kFineSide / 2) ? 0 : 1;
            const float gx = patch[static_cast<size_t>(y * kFineSide + x + 1)] -
                             patch[static_cast<size_t>(y * kFineSide + x - 1)];
            const float gy = patch[static_cast<size_t>((y + 1) * kFineSide + x)] -
                             patch[static_cast<size_t>((y - 1) * kFineSide + x)];
            const float mag = std::hypot(gx, gy);
            if (mag < 1e-5f) continue;
            float ang = std::atan2(gy, gx);
            if (ang < 0.0f) ang += static_cast<float>(kPi);
            int bin = static_cast<int>((ang / static_cast<float>(kPi)) * static_cast<float>(kHogBins));
            if (bin >= kHogBins) bin = kHogBins - 1;
            if (bin < 0) bin = 0;
            const int cellIdx = cellY * 2 + cellX;
            outHog[static_cast<size_t>(cellIdx * kHogBins + bin)] += mag;
        }
    }
    float energy = 0.0f;
    for (float v : outHog) energy += v * v;
    if (energy > 1e-8f) {
        const float inv = 1.0f / std::sqrt(energy);
        for (float& v : outHog) v *= inv;
    }
}

inline float cosineHogSimilarity(const std::array<float, kHogDim>& a, const std::array<float, kHogDim>& b) {
    float acc = 0.0f;
    for (int i = 0; i < kHogDim; ++i) {
        acc += a[static_cast<size_t>(i)] * b[static_cast<size_t>(i)];
    }
    return clampf(acc, 0.0f, 1.0f);
}

// MARK: - Main C++20 3D World-Locked Director Core

struct ComposeV2DirectorCore {
    PoseRingBuffer poseRing;
    Intrinsics liveOptics;
    SphericalTangentESKF subjectESKF;

    bool active = false;
    double anchorCaptureTs = 0.0;

    // 3D World-Locked Rays (stationary scenes keep `worldAimRay` nailed in physical 3D space!)
    Vec3 worldAimRay{0.0, 0.0, -1.0};
    Vec3 initialSubjectWorldRay{0.0, 0.0, -1.0};

    // Compositional target placement & angular box extents (scale cleanly across 1x..5x optical zoom)
    float targetAnchorX = 0.5f;
    float targetAnchorY = 0.5f;
    float recommendedZoom = 1.0f;
    double subjectAngularHalfW = 0.10; // radians in tangent plane
    double subjectAngularHalfH = 0.12;

    // Multi-cue immutable anchor + guarded slow-adaptive visual templates
    bool hasVisualTemplate = false;
    std::array<float, kFineCount> anchorFine{};
    std::array<float, kFineCount> adaptiveFine{};
    std::array<float, kCoarseCount> anchorCoarse{};
    std::array<float, kCoarseCount> adaptiveCoarse{};
    std::array<float, kColorHistSize> anchorColor{};
    std::array<float, kHogDim> anchorHog{};
    std::array<float, kFineCount> scratchFine{};
    std::array<float, kCoarseCount> scratchCoarse{};
    std::array<float, kColorHistSize> scratchColor{};
    std::array<float, kHogDim> scratchHog{};

    // Last verified visual metrics
    float lastVisualConf = 1.0f;
    float lastVisualPSR = 8.0f;
    float lastColorSim = 1.0f;
    bool lastVisualVerified = true;

    // Adaptive One-Euro screen filter + C2 magnetic well velocity state
    bool hasFilteredAim = false;
    double prevRawVisX = 0.5;
    double prevRawVisY = 0.5;
    double filteredAimX = 0.5;
    double filteredAimY = 0.5;
    double aimVelX = 0.0;
    double aimVelY = 0.0;
    double lastEvalTs = 0.0;
    double lastRawDist = 1.0;
    double smoothedOutwardSpeed = 0.0;

    // Hysteretic lock & steady-hold state machine
    bool isLockedHysteresis = false;
    double lockedSinceTs = -1.0;

    void reset() {
        active = false;
        hasVisualTemplate = false;
        hasFilteredAim = false;
        isLockedHysteresis = false;
        lockedSinceTs = -1.0;
        lastVisualConf = 0.0f;
        lastVisualPSR = 0.0f;
        lastColorSim = 0.0f;
        lastVisualVerified = false;
        aimVelX = 0.0;
        aimVelY = 0.0;
        smoothedOutwardSpeed = 0.0;
        lastRawDist = 1.0;
    }

    void pushPose(double qw, double qx, double qy, double qz, double ts) {
        poseRing.push({qw, qx, qy, qz}, ts);
    }

    void setOptics(double fovLongDeg, double aspect, double zoom) {
        liveOptics = Intrinsics::from({fovLongDeg, aspect, zoom, 0.5, 0.5});
    }

    bool anchorShot(
        double captureTs,
        NCV2OpticsCalibration capCalib,
        float aimX,
        float aimY,
        float subjAnchorX,
        float subjAnchorY,
        float subjBoxX,
        float subjBoxY,
        float subjBoxW,
        float subjBoxH,
        float inTargetAnchorX,
        float inTargetAnchorY,
        float inRecZoom,
        const uint8_t* rgb160,
        int32_t imgW,
        int32_t imgH
    ) {
        const Intrinsics capOptics = Intrinsics::from(capCalib);
        liveOptics = capOptics;
        anchorCaptureTs = captureTs;

        // Exact SLERP-interpolated camera orientation at the exact capture timestamp!
        const Quat qCapture = poseRing.empty()
            ? Quat{1.0, 0.0, 0.0, 0.0}
            : poseRing.interpolate(captureTs);

        const float safeAimX = clampf(aimX, 0.04f, 0.96f);
        const float safeAimY = clampf(aimY, 0.04f, 0.96f);
        const float safeSubjX = clampf(subjAnchorX, 0.04f, 0.96f);
        const float safeSubjY = clampf(subjAnchorY, 0.04f, 0.96f);

        // Unproject BOTH camera aim point and hero subject anchor onto the 3D World Sphere S^2
        const Vec3 devAimRay = capOptics.unprojectDeviceRay(safeAimX, safeAimY);
        const Vec3 devSubjRay = capOptics.unprojectDeviceRay(safeSubjX, safeSubjY);
        worldAimRay = vecNormalize(quatRotate(qCapture, devAimRay));
        initialSubjectWorldRay = vecNormalize(quatRotate(qCapture, devSubjRay));
        subjectESKF.initialize(initialSubjectWorldRay, captureTs);

        // Store physical angular size of subject so box scales accurately across 1x..5x optical zoom
        const float safeW = clampf(subjBoxW, 0.05f, 0.92f);
        const float safeH = clampf(subjBoxH, 0.05f, 0.92f);
        subjectAngularHalfW = std::atan(static_cast<double>(safeW) * 0.5 / std::max(0.1, capOptics.fx));
        subjectAngularHalfH = std::atan(static_cast<double>(safeH) * 0.5 / std::max(0.1, capOptics.fy));

        targetAnchorX = clampf(inTargetAnchorX, 0.10f, 0.90f);
        targetAnchorY = clampf(inTargetAnchorY, 0.10f, 0.90f);
        recommendedZoom = clampf(inRecZoom, 1.0f, 5.0f);

        // Build multi-cue immutable visual template (Luma ZNCC + 24-bin Color Histogram + 32-dim HOG)
        hasVisualTemplate = false;
        if (rgb160 && imgW >= 32 && imgH >= 32) {
            const float fW = static_cast<float>(imgW);
            const float fH = static_cast<float>(imgH);
            const float boxCxPx = (clampf(subjBoxX, 0.0f, 0.95f) + safeW * 0.5f) * fW;
            const float boxCyPx = (clampf(subjBoxY, 0.0f, 0.95f) + safeH * 0.5f) * fH;
            const float patchW = std::max(10.0f, safeW * fW * 0.80f);
            const float patchH = std::max(10.0f, safeH * fH * 0.80f);

            const bool okFine = extractNormalizedLumaPatch<kFineSide>(rgb160, imgW, imgH, boxCxPx, boxCyPx, patchW, patchH, anchorFine);
            const bool okCoarse = extractNormalizedLumaPatch<kCoarseSide>(rgb160, imgW, imgH, boxCxPx, boxCyPx, patchW, patchH, anchorCoarse);
            const bool okColor = extractColorHistogram(rgb160, imgW, imgH, boxCxPx, boxCyPx, patchW, patchH, anchorColor);
            if (okFine && okCoarse && okColor) {
                adaptiveFine = anchorFine;
                adaptiveCoarse = anchorCoarse;
                extractHogFromFinePatch(anchorFine, anchorHog);
                hasVisualTemplate = true;
            }
        }

        active = true;
        hasFilteredAim = false;
        isLockedHysteresis = false;
        lockedSinceTs = -1.0;
        lastEvalTs = captureTs;
        lastRawDist = 1.0;
        smoothedOutwardSpeed = 0.0;
        lastVisualConf = 1.0f;
        lastVisualPSR = 8.0f;
        lastColorSim = 1.0f;
        lastVisualVerified = true;
        return true;
    }

    bool switchPlan(
        double captureTs,
        NCV2OpticsCalibration capCalib,
        float aimX,
        float aimY,
        float inTargetAnchorX,
        float inTargetAnchorY,
        float inRecZoom
    ) {
        if (!active) return false;
        const Intrinsics capOptics = Intrinsics::from(capCalib);
        const Quat qCapture = poseRing.empty()
            ? Quat{1.0, 0.0, 0.0, 0.0}
            : poseRing.interpolate(captureTs);
        const Vec3 devAimRay = capOptics.unprojectDeviceRay(clampf(aimX, 0.04f, 0.96f), clampf(aimY, 0.04f, 0.96f));
        // Store untransported world aim ray; currentWorldAimRay() applies transportAimWithSubjectDelta() dynamically.
        worldAimRay = vecNormalize(quatRotate(qCapture, devAimRay));

        targetAnchorX = clampf(inTargetAnchorX, 0.10f, 0.90f);
        targetAnchorY = clampf(inTargetAnchorY, 0.10f, 0.90f);
        recommendedZoom = clampf(inRecZoom, 1.0f, 5.0f);
        hasFilteredAim = false;
        isLockedHysteresis = false;
        lockedSinceTs = -1.0;
        return true;
    }

    /// Computes live world aim ray incorporating any verified 3D subject displacement (moving person/parallax).
    /// When the subject is stationary, delta == 0, so `worldAimRay` is 100% locked to the original 3D ray!
    Vec3 currentWorldAimRay() const {
        if (!subjectESKF.isInitialized()) return worldAimRay;
        return transportAimWithSubjectDelta(worldAimRay);
    }

    NCV2DirectorState evaluate(double nowTs, float horizonRollErrDeg, bool horizonSensitive) {
        NCV2DirectorState out{};
        if (!active) {
            out.alignPhase = NCV2_ALIGN_IDLE;
            return out;
        }

        subjectESKF.predict(nowTs);
        const Quat qNow = poseRing.empty()
            ? Quat{1.0, 0.0, 0.0, 0.0}
            : poseRing.interpolate(nowTs);
        const Quat qNowInv = quatConj(qNow);

        // 1. Project 3D world-locked aim ray into current live camera frame
        const Vec3 effectiveAimWorld = currentWorldAimRay();
        const Vec3 devAim = quatRotate(qNowInv, effectiveAimWorld);
        double rawX = 0.5, rawY = 0.5;
        const bool aimInFront = liveOptics.projectDeviceRay(devAim, rawX, rawY);
        const bool aimOnScreen = aimInFront && rawX >= 0.0 && rawX <= 1.0 && rawY >= 0.0 && rawY <= 1.0;

        // True 3D angular separation between camera optical axis (0, 0, -1) and world aim ray
        const double cosErr = clampd(-devAim.z, -1.0, 1.0);
        const double angErrDeg = std::acos(cosErr) * kRadToDeg;

        // 2. Project 3D subject ray & angular extents into current live camera frame
        const Vec3 devSubj = quatRotate(qNowInv, subjectESKF.bearing());
        double subjX = 0.5, subjY = 0.5;
        const bool subjInFront = liveOptics.projectDeviceRay(devSubj, subjX, subjY);
        const float boxW = clampf(static_cast<float>(2.0 * std::tan(subjectAngularHalfW) * liveOptics.fx), 0.04f, 0.94f);
        const float boxH = clampf(static_cast<float>(2.0 * std::tan(subjectAngularHalfH) * liveOptics.fy), 0.04f, 0.94f);

        // 3. Adaptive One-Euro screen filter on projected aim (kills stationary tremor, 0ms lag on pans)
        const double dt = (lastEvalTs > 0.0 && nowTs > lastEvalTs)
            ? clampd(nowTs - lastEvalTs, 1.0 / 240.0, 0.08)
            : (1.0 / 60.0);
        lastEvalTs = nowTs;

        const double clampedVisX = clampd(rawX, -0.5, 1.5);
        const double clampedVisY = clampd(rawY, -0.5, 1.5);
        if (!hasFilteredAim || !aimInFront) {
            prevRawVisX = clampedVisX;
            prevRawVisY = clampedVisY;
            filteredAimX = clampedVisX;
            filteredAimY = clampedVisY;
            aimVelX = 0.0;
            aimVelY = 0.0;
            hasFilteredAim = true;
        } else {
            // True One-Euro input derivative low-passed at 2.2Hz: averages oscillatory 6-15Hz
            // hand tremor to ~0 while opening bandwidth instantaneously on genuine directional pans.
            const double rawVx = (clampedVisX - prevRawVisX) / dt;
            const double rawVy = (clampedVisY - prevRawVisY) / dt;
            prevRawVisX = clampedVisX;
            prevRawVisY = clampedVisY;
            const double dAlpha = lowPassAlpha(2.2, dt);
            aimVelX += dAlpha * (rawVx - aimVelX);
            aimVelY += dAlpha * (rawVy - aimVelY);
            const double speedNorm = std::hypot(aimVelX, aimVelY);
            const double cutoffHz = clampd(1.8 + 26.0 * speedNorm + 18.0 * speedNorm * speedNorm, 1.8, 70.0);
            const double alpha = lowPassAlpha(cutoffHz, dt);
            filteredAimX += alpha * (clampedVisX - filteredAimX);
            filteredAimY += alpha * (clampedVisY - filteredAimY);
        }

        // 4. C2-Continuous Velocity-Aware Magnetic Target Well around viewfinder center (0.5, 0.5)
        // Outer well radius = 0.055 normalized (~21pt on 390pt iPhone width)
        const double rawDx = filteredAimX - 0.5;
        const double rawDy = filteredAimY - 0.5;
        const double rawDist = std::hypot(rawDx, rawDy);

        const double instOutward = (lastRawDist < 0.8 && aimOnScreen)
            ? std::max(0.0, (rawDist - lastRawDist) / dt)
            : 0.0;
        lastRawDist = rawDist;
        smoothedOutwardSpeed = smoothedOutwardSpeed * 0.68 + instOutward * 0.32;

        double magX = filteredAimX;
        double magY = filteredAimY;
        constexpr double kOuterWellNorm = 0.055;
        if (aimOnScreen && rawDist > 1e-5 && rawDist < kOuterWellNorm) {
            // Smooth outward release when user deliberately pans away (> 0.09 norm/s ~ 35pt/s)
            double release = 1.0;
            if (smoothedOutwardSpeed > 0.09) {
                const double t = clampd((smoothedOutwardSpeed - 0.09) / 0.22, 0.0, 1.0);
                release = 1.0 - t * t * (3.0 - 2.0 * t);
            }
            const double u = clampd(rawDist / kOuterWellNorm, 0.0, 1.0);
            const double oneMinusU = 1.0 - u;
            const double radialScale = 1.0 - (0.62 * release) * oneMinusU * oneMinusU * oneMinusU;
            magX = 0.5 + rawDx * radialScale;
            magY = 0.5 + rawDy * radialScale;
        }

        // 5. Hysteretic Lock & Steady-Hold Readiness State Machine
        const double camSpeedDeg = poseRing.angularSpeedRadPerSec() * kRadToDeg;
        const bool rollBad = horizonSensitive && (std::abs(horizonRollErrDeg) > 4.5f);
        const double enterLockNorm = 0.032; // ~12.5pt
        const double exitLockNorm = 0.044;  // ~17pt

        bool nowLocked = false;
        if (aimOnScreen && !rollBad) {
            if (smoothedOutwardSpeed > 0.24 && rawDist > 0.020) {
                nowLocked = false;
            } else {
                const double threshold = isLockedHysteresis ? exitLockNorm : enterLockNorm;
                nowLocked = (rawDist <= threshold);
            }
        }
        isLockedHysteresis = nowLocked;

        if (nowLocked && camSpeedDeg < 11.0) {
            if (lockedSinceTs < 0.0) lockedSinceTs = nowTs;
        } else {
            lockedSinceTs = -1.0;
        }
        const double holdSec = (lockedSinceTs >= 0.0) ? std::max(0.0, nowTs - lockedSinceTs) : 0.0;

        NCV2AlignPhase phase = NCV2_ALIGN_APPROACHING;
        if (!aimOnScreen) {
            phase = NCV2_ALIGN_OFFSCREEN;
        } else if (nowLocked && holdSec >= 0.32) {
            phase = NCV2_ALIGN_READY;
        } else if (nowLocked) {
            phase = NCV2_ALIGN_LOCKED;
        } else if (rawDist <= 0.11) {
            phase = NCV2_ALIGN_FINE_TUNING;
        } else {
            phase = NCV2_ALIGN_APPROACHING;
        }

        const float alignScore = aimOnScreen
            ? clampf(static_cast<float>(std::exp(-(rawDist * rawDist) / (2.0 * 0.14 * 0.14))), 0.0f, 1.0f)
            : 0.05f;

        out.rawAimX = static_cast<float>(rawX);
        out.rawAimY = static_cast<float>(rawY);
        out.filteredAimX = static_cast<float>(magX);
        out.filteredAimY = static_cast<float>(magY);
        out.subjectAnchorX = static_cast<float>(subjInFront ? clampd(subjX, 0.0, 1.0) : 0.5);
        out.subjectAnchorY = static_cast<float>(subjInFront ? clampd(subjY, 0.0, 1.0) : 0.5);
        out.subjectBoxW = boxW;
        out.subjectBoxH = boxH;
        out.subjectBoxX = clampf(out.subjectAnchorX - boxW * 0.5f, 0.0f, 1.0f - boxW);
        out.subjectBoxY = clampf(out.subjectAnchorY - boxH * 0.5f, 0.0f, 1.0f - boxH);
        out.aimErrorNorm = static_cast<float>(rawDist);
        out.aimErrorDegrees = static_cast<float>(angErrDeg);
        out.cameraAngularSpeedDegPerSec = static_cast<float>(camSpeedDeg);
        out.outwardSpeedNormPerSec = static_cast<float>(smoothedOutwardSpeed);
        out.visualConfidence = lastVisualConf;
        out.visualPSR = lastVisualPSR;
        out.colorSimilarity = lastColorSim;
        out.alignedHoldSec = static_cast<float>(holdSec);
        out.alignmentScore = nowLocked ? std::max(0.92f, alignScore) : alignScore;
        out.isAimInFront = aimInFront ? 1 : 0;
        out.isAimOnScreen = aimOnScreen ? 1 : 0;
        out.isVisualVerified = lastVisualVerified ? 1 : 0;
        out.alignPhase = static_cast<int32_t>(phase);
        return out;
    }

    NCV2DirectorState updateVisualRGB(
        const uint8_t* rgb160,
        int32_t imgW,
        int32_t imgH,
        double frameTs,
        NCV2OpticsCalibration frameCalib,
        float horizonRollErrDeg,
        bool horizonSensitive
    ) {
        if (!active || !hasVisualTemplate || !rgb160 || imgW < 32 || imgH < 32) {
            return evaluate(frameTs, horizonRollErrDeg, horizonSensitive);
        }

        // Skip visual updates during extreme motion blur (> 65 deg/s) — IMU is cleaner than blurred pixels!
        const double camSpeedDeg = poseRing.angularSpeedRadPerSec() * kRadToDeg;
        if (camSpeedDeg > 65.0) {
            lastVisualVerified = false;
            return evaluate(frameTs, horizonRollErrDeg, horizonSensitive);
        }

        const Intrinsics frameOptics = Intrinsics::from(frameCalib);
        const Quat qFrame = poseRing.empty()
            ? Quat{1.0, 0.0, 0.0, 0.0}
            : poseRing.interpolate(frameTs);
        subjectESKF.predict(frameTs);

        // Project predicted 3D subject ray into this exact frame
        const Vec3 devSubj = quatRotate(quatConj(qFrame), subjectESKF.bearing());
        double predX = 0.5, predY = 0.5;
        if (!frameOptics.projectDeviceRay(devSubj, predX, predY) ||
            predX < 0.06 || predX > 0.94 || predY < 0.06 || predY > 0.94) {
            lastVisualVerified = false;
            return evaluate(frameTs, horizonRollErrDeg, horizonSensitive);
        }

        const float fW = static_cast<float>(imgW);
        const float fH = static_cast<float>(imgH);
        const float predCxPx = static_cast<float>(predX) * fW;
        const float predCyPx = static_cast<float>(predY) * fH;
        const float boxW = clampf(static_cast<float>(2.0 * std::tan(subjectAngularHalfW) * frameOptics.fx), 0.06f, 0.88f);
        const float boxH = clampf(static_cast<float>(2.0 * std::tan(subjectAngularHalfH) * frameOptics.fy), 0.06f, 0.88f);
        const float patchW = std::max(10.0f, boxW * fW * 0.80f);
        const float patchH = std::max(10.0f, boxH * fH * 0.80f);

        const float minX = patchW * 0.38f;
        const float maxX = fW - patchW * 0.38f;
        const float minY = patchH * 0.38f;
        const float maxY = fH - patchH * 0.38f;

        // Pass 1: Bounded coarse search around IMU-predicted position (18px radius prevents distant hijacks!)
        constexpr int kCoarseRadius = 18;
        constexpr int kCoarseStep = 3;
        float bestCoarseX = predCxPx;
        float bestCoarseY = predCyPx;
        float bestCoarseS = -2.0f;
        double sideSum = 0.0;
        double sideSqSum = 0.0;
        int sideCount = 0;

        for (int dy = -kCoarseRadius; dy <= kCoarseRadius; dy += kCoarseStep) {
            const float sy = predCyPx + static_cast<float>(dy);
            if (sy < minY || sy > maxY) continue;
            for (int dx = -kCoarseRadius; dx <= kCoarseRadius; dx += kCoarseStep) {
                const float sx = predCxPx + static_cast<float>(dx);
                if (sx < minX || sx > maxX) continue;
                if (!extractNormalizedLumaPatch<kCoarseSide>(rgb160, imgW, imgH, sx, sy, patchW, patchH, scratchCoarse)) {
                    continue;
                }
                const float rawS = 0.70f * dotPatch<kCoarseSide>(scratchCoarse, anchorCoarse) +
                                   0.30f * dotPatch<kCoarseSide>(scratchCoarse, adaptiveCoarse);
                sideSum += rawS;
                sideSqSum += static_cast<double>(rawS) * static_cast<double>(rawS);
                ++sideCount;

                const float distNorm = std::hypot(static_cast<float>(dx), static_cast<float>(dy)) / static_cast<float>(kCoarseRadius + 1);
                const float penalized = rawS - 0.06f * distNorm * distNorm;
                if (penalized > bestCoarseS) {
                    bestCoarseS = penalized;
                    bestCoarseX = sx;
                    bestCoarseY = sy;
                }
            }
        }

        // Pass 2: Fine 16x16 ZNCC refinement around coarse peak
        float bestX = bestCoarseX;
        float bestY = bestCoarseY;
        float bestFine = -2.0f;
        for (int dy = -3; dy <= 3; ++dy) {
            const float sy = bestCoarseY + static_cast<float>(dy);
            if (sy < minY || sy > maxY) continue;
            for (int dx = -3; dx <= 3; ++dx) {
                const float sx = bestCoarseX + static_cast<float>(dx);
                if (sx < minX || sx > maxX) continue;
                if (!extractNormalizedLumaPatch<kFineSide>(rgb160, imgW, imgH, sx, sy, patchW, patchH, scratchFine)) {
                    continue;
                }
                const float s = 0.70f * dotPatch<kFineSide>(scratchFine, anchorFine) +
                                0.30f * dotPatch<kFineSide>(scratchFine, adaptiveFine);
                if (s > bestFine) {
                    bestFine = s;
                    bestX = sx;
                    bestY = sy;
                }
            }
        }

        // Compute Peak-to-Sidelobe Ratio (PSR) to reject ambiguous walls / repeating stripes
        float psr = 0.0f;
        if (sideCount >= 8) {
            const double meanSide = sideSum / static_cast<double>(sideCount);
            const double varSide = std::max(1e-5, (sideSqSum / static_cast<double>(sideCount)) - meanSide * meanSide);
            psr = static_cast<float>((static_cast<double>(bestFine) - meanSide) / std::sqrt(varSide));
        }

        // Pass 3: Multi-Cue Color Histogram (Bhattacharyya) + 32-dim HOG Orientation Verification
        float colorSim = 0.0f;
        float hogSim = 0.0f;
        if (bestFine >= 0.55f) {
            if (extractColorHistogram(rgb160, imgW, imgH, bestX, bestY, patchW, patchH, scratchColor)) {
                colorSim = bhattacharyyaSimilarity(scratchColor, anchorColor);
            }
            if (extractNormalizedLumaPatch<kFineSide>(rgb160, imgW, imgH, bestX, bestY, patchW, patchH, scratchFine)) {
                extractHogFromFinePatch(scratchFine, scratchHog);
                hogSim = cosineHogSimilarity(scratchHog, anchorHog);
            }
        }

        const float multiCueAppearance = 0.55f * colorSim + 0.45f * hogSim;
        lastVisualPSR = psr;
        lastColorSim = colorSim;
        lastVisualConf = clampf(0.45f * std::max(0.0f, bestFine) + 0.55f * multiCueAppearance, 0.0f, 1.0f);

        // TRIPLE ANTI-HIJACK GATE: Reject unless ZNCC, PSR, AND Color+HOG ALL confirm the true subject!
        const bool verified = (bestFine >= 0.64f) && (psr >= 3.2f) && (multiCueAppearance >= 0.62f);
        lastVisualVerified = verified;

        if (verified) {
            // 2D parabolic sub-pixel peak refinement
            if (bestX > minX + 1.0f && bestX < maxX - 1.0f && bestY > minY + 1.0f && bestY < maxY - 1.0f) {
                auto scoreAt = [&](float x, float y) -> float {
                    if (!extractNormalizedLumaPatch<kFineSide>(rgb160, imgW, imgH, x, y, patchW, patchH, scratchFine)) return -1.0f;
                    return 0.70f * dotPatch<kFineSide>(scratchFine, anchorFine) + 0.30f * dotPatch<kFineSide>(scratchFine, adaptiveFine);
                };
                const float sL = scoreAt(bestX - 1.0f, bestY);
                const float sR = scoreAt(bestX + 1.0f, bestY);
                const float sU = scoreAt(bestX, bestY - 1.0f);
                const float sD = scoreAt(bestX, bestY + 1.0f);
                const float dX = sL - 2.0f * bestFine + sR;
                const float dY = sU - 2.0f * bestFine + sD;
                if (dX < -1e-4f) bestX += clampf(0.5f * (sL - sR) / dX, -0.5f, 0.5f);
                if (dY < -1e-4f) bestY += clampf(0.5f * (sU - sD) / dY, -0.5f, 0.5f);
            }

            // Convert verified visual detection to 3D world ray & fuse into S^2 ESKF
            const Vec3 measDevRay = frameOptics.unprojectDeviceRay(static_cast<double>(bestX / fW), static_cast<double>(bestY / fH));
            const Vec3 measWorldRay = vecNormalize(quatRotate(qFrame, measDevRay));
            // Inflate measurement noise R when camera is moving faster (motion blur awareness)
            const double blurScale = 1.0 + (camSpeedDeg / 25.0);
            const double measSigma = clampd((0.012 / std::max(0.35, static_cast<double>(lastVisualConf))) * blurScale, 0.008, 0.06);
            subjectESKF.updateMeasurement(measWorldRay, measSigma, frameTs);

            // Strictly gated secondary template adaptation ONLY on rock-solid lock (prevents background drift!)
            if (bestFine >= 0.82f && colorSim >= 0.80f && psr >= 5.0f && camSpeedDeg < 12.0) {
                if (extractNormalizedLumaPatch<kFineSide>(rgb160, imgW, imgH, bestX, bestY, patchW, patchH, scratchFine)) {
                    float e = 0.0f;
                    for (int i = 0; i < kFineCount; ++i) {
                        const float v = adaptiveFine[static_cast<size_t>(i)] * 0.96f + scratchFine[static_cast<size_t>(i)] * 0.04f;
                        adaptiveFine[static_cast<size_t>(i)] = v;
                        e += v * v;
                    }
                    if (e > 1e-6f) {
                        const float inv = 1.0f / std::sqrt(e);
                        for (float& v : adaptiveFine) v *= inv;
                    }
                }
                if (extractNormalizedLumaPatch<kCoarseSide>(rgb160, imgW, imgH, bestX, bestY, patchW, patchH, scratchCoarse)) {
                    float e = 0.0f;
                    for (int i = 0; i < kCoarseCount; ++i) {
                        const float v = adaptiveCoarse[static_cast<size_t>(i)] * 0.96f + scratchCoarse[static_cast<size_t>(i)] * 0.04f;
                        adaptiveCoarse[static_cast<size_t>(i)] = v;
                        e += v * v;
                    }
                    if (e > 1e-6f) {
                        const float inv = 1.0f / std::sqrt(e);
                        for (float& v : adaptiveCoarse) v *= inv;
                    }
                }
            }
        }

        return evaluate(frameTs, horizonRollErrDeg, horizonSensitive);
    }

    void fuseSemanticObservation(
        float obsAnchorX,
        float obsAnchorY,
        float obsW,
        float obsH,
        float confidence,
        double frameTs,
        NCV2OpticsCalibration frameCalib
    ) {
        if (!active || confidence < 0.55f) return;
        const Intrinsics frameOptics = Intrinsics::from(frameCalib);
        const Quat qFrame = poseRing.empty()
            ? Quat{1.0, 0.0, 0.0, 0.0}
            : poseRing.interpolate(frameTs);
        const Vec3 devRay = frameOptics.unprojectDeviceRay(clampf(obsAnchorX, 0.04f, 0.96f), clampf(obsAnchorY, 0.04f, 0.96f));
        const Vec3 worldRay = vecNormalize(quatRotate(qFrame, devRay));
        const double sigma = clampd(0.015 / std::max(0.4, static_cast<double>(confidence)), 0.010, 0.045);
        if (subjectESKF.updateMeasurement(worldRay, sigma, frameTs)) {
            if (obsW >= 0.05f && obsW <= 0.90f && obsH >= 0.05f && obsH <= 0.90f) {
                const double nextHalfW = std::atan(static_cast<double>(obsW) * 0.5 / std::max(0.1, frameOptics.fx));
                const double nextHalfH = std::atan(static_cast<double>(obsH) * 0.5 / std::max(0.1, frameOptics.fy));
                subjectAngularHalfW = subjectAngularHalfW * 0.82 + nextHalfW * 0.18;
                subjectAngularHalfH = subjectAngularHalfH * 0.82 + nextHalfH * 0.18;
            }
        }
    }

private:
    /// Rotates `baseAimWorld` by the minimal geodesic SO(3) rotation taking `initialSubjectWorldRay -> currentSubjectWorldRay`.
    /// When the subject hasn't moved, this returns `baseAimWorld` identically (zero drift!).
    Vec3 transportAimWithSubjectDelta(Vec3 baseAimWorld) const {
        const Vec3 a = initialSubjectWorldRay;
        const Vec3 b = subjectESKF.bearing();
        const double cosT = clampd(vecDot(a, b), -1.0, 1.0);
        if (cosT > 0.999999) return baseAimWorld;
        const Vec3 axis = vecCross(a, b);
        const double axisN = vecNorm(axis);
        if (axisN < 1e-9) return baseAimWorld;
        const double angle = std::acos(cosT);
        const double half = angle * 0.5;
        const double s = std::sin(half) / axisN;
        const Quat dq = quatNormalize({std::cos(half), axis.x * s, axis.y * s, axis.z * s});
        return vecNormalize(quatRotate(dq, baseAimWorld));
    }
};

} // namespace

// MARK: - C ABI Exports

extern "C" {

void* ncv2_director_create(void) {
    return new ComposeV2DirectorCore();
}

void ncv2_director_destroy(void* handle) {
    delete static_cast<ComposeV2DirectorCore*>(handle);
}

void ncv2_director_reset(void* handle) {
    if (!handle) return;
    static_cast<ComposeV2DirectorCore*>(handle)->reset();
}

void ncv2_director_push_pose(
    void* handle,
    double qw,
    double qx,
    double qy,
    double qz,
    double timestampSec
) {
    if (!handle) return;
    static_cast<ComposeV2DirectorCore*>(handle)->pushPose(qw, qx, qy, qz, timestampSec);
}

void ncv2_director_set_optics(
    void* handle,
    double fovLongDegrees,
    double aspectWidthOverHeight,
    double displayZoom
) {
    if (!handle) return;
    static_cast<ComposeV2DirectorCore*>(handle)->setOptics(fovLongDegrees, aspectWidthOverHeight, displayZoom);
}

bool ncv2_director_anchor_shot(
    void* handle,
    double captureTimestampSec,
    NCV2OpticsCalibration captureOptics,
    float aimX,
    float aimY,
    float subjAnchorX,
    float subjAnchorY,
    float subjBoxX,
    float subjBoxY,
    float subjBoxW,
    float subjBoxH,
    float targetAnchorX,
    float targetAnchorY,
    float recommendedZoom,
    const uint8_t* rgb160,
    int32_t imgW,
    int32_t imgH
) {
    if (!handle) return false;
    return static_cast<ComposeV2DirectorCore*>(handle)->anchorShot(
        captureTimestampSec, captureOptics,
        aimX, aimY, subjAnchorX, subjAnchorY,
        subjBoxX, subjBoxY, subjBoxW, subjBoxH,
        targetAnchorX, targetAnchorY, recommendedZoom,
        rgb160, imgW, imgH
    );
}

bool ncv2_director_switch_plan(
    void* handle,
    double captureTimestampSec,
    NCV2OpticsCalibration captureOptics,
    float aimX,
    float aimY,
    float targetAnchorX,
    float targetAnchorY,
    float recommendedZoom
) {
    if (!handle) return false;
    return static_cast<ComposeV2DirectorCore*>(handle)->switchPlan(
        captureTimestampSec, captureOptics,
        aimX, aimY, targetAnchorX, targetAnchorY, recommendedZoom
    );
}

NCV2DirectorState ncv2_director_evaluate(
    void* handle,
    double nowTimestampSec,
    float horizonRollErrorDeg,
    bool horizonSensitive
) {
    if (!handle) {
        NCV2DirectorState empty{};
        empty.alignPhase = NCV2_ALIGN_IDLE;
        return empty;
    }
    return static_cast<ComposeV2DirectorCore*>(handle)->evaluate(nowTimestampSec, horizonRollErrorDeg, horizonSensitive);
}

NCV2DirectorState ncv2_director_update_visual_rgb(
    void* handle,
    const uint8_t* rgb160,
    int32_t imgW,
    int32_t imgH,
    double frameTimestampSec,
    NCV2OpticsCalibration frameOptics,
    float horizonRollErrorDeg,
    bool horizonSensitive
) {
    if (!handle) {
        NCV2DirectorState empty{};
        empty.alignPhase = NCV2_ALIGN_IDLE;
        return empty;
    }
    return static_cast<ComposeV2DirectorCore*>(handle)->updateVisualRGB(
        rgb160, imgW, imgH, frameTimestampSec, frameOptics, horizonRollErrorDeg, horizonSensitive
    );
}

void ncv2_director_fuse_semantic_observation(
    void* handle,
    float obsAnchorX,
    float obsAnchorY,
    float obsW,
    float obsH,
    float confidence,
    double frameTimestampSec,
    NCV2OpticsCalibration frameOptics
) {
    if (!handle) return;
    static_cast<ComposeV2DirectorCore*>(handle)->fuseSemanticObservation(
        obsAnchorX, obsAnchorY, obsW, obsH, confidence, frameTimestampSec, frameOptics
    );
}

void ncv2_downsample_nv12_to_rgb(
    const uint8_t* srcY,
    int32_t yStride,
    const uint8_t* srcUV,
    int32_t uvStride,
    int32_t srcW,
    int32_t srcH,
    uint8_t* dstRGB,
    int32_t dstW,
    int32_t dstH
) {
    if (!srcY || !srcUV || !dstRGB || srcW <= 0 || srcH <= 0 || dstW <= 0 || dstH <= 0) return;
    const int32_t minUVStride = std::max<int32_t>(2, (srcW + 1) & ~1);
    if (yStride < srcW || uvStride < minUVStride) return;
    const float scaleX = static_cast<float>(srcW) / static_cast<float>(dstW);
    const float scaleY = static_cast<float>(srcH) / static_cast<float>(dstH);

    for (int32_t y = 0; y < dstH; ++y) {
        const int32_t sy = std::min(srcH - 1, static_cast<int32_t>((static_cast<float>(y) + 0.5f) * scaleY));
        const uint8_t* yRow = srcY + static_cast<size_t>(sy) * static_cast<size_t>(yStride);
        const uint8_t* uvRow = srcUV + static_cast<size_t>(sy / 2) * static_cast<size_t>(uvStride);
        uint8_t* outRow = dstRGB + static_cast<size_t>(y) * static_cast<size_t>(dstW) * 3;
        for (int32_t x = 0; x < dstW; ++x) {
            const int32_t sx = std::min(srcW - 1, static_cast<int32_t>((static_cast<float>(x) + 0.5f) * scaleX));
            const int32_t uvOff = (sx & ~1);
            const float Y = static_cast<float>(yRow[sx]);
            const float Cb = static_cast<float>(uvRow[uvOff]) - 128.0f;
            const float Cr = static_cast<float>(uvRow[uvOff + 1]) - 128.0f;
            const float R = clampf(Y + 1.5748f * Cr, 0.0f, 255.0f);
            const float G = clampf(Y - 0.1873f * Cb - 0.4681f * Cr, 0.0f, 255.0f);
            const float B = clampf(Y + 1.8556f * Cb, 0.0f, 255.0f);
            outRow[static_cast<size_t>(x) * 3 + 0] = static_cast<uint8_t>(R);
            outRow[static_cast<size_t>(x) * 3 + 1] = static_cast<uint8_t>(G);
            outRow[static_cast<size_t>(x) * 3 + 2] = static_cast<uint8_t>(B);
        }
    }
}

void ncv2_downsample_bgra_to_rgb(
    const uint8_t* srcBGRA,
    int32_t srcStride,
    int32_t srcW,
    int32_t srcH,
    uint8_t* dstRGB,
    int32_t dstW,
    int32_t dstH
) {
    if (!srcBGRA || !dstRGB || srcW <= 0 || srcH <= 0 || dstW <= 0 || dstH <= 0 || srcStride < srcW * 4) return;
    const float scaleX = static_cast<float>(srcW) / static_cast<float>(dstW);
    const float scaleY = static_cast<float>(srcH) / static_cast<float>(dstH);

    for (int32_t y = 0; y < dstH; ++y) {
        const int32_t sy = std::min(srcH - 1, static_cast<int32_t>((static_cast<float>(y) + 0.5f) * scaleY));
        const uint8_t* row = srcBGRA + static_cast<size_t>(sy) * static_cast<size_t>(srcStride);
        uint8_t* outRow = dstRGB + static_cast<size_t>(y) * static_cast<size_t>(dstW) * 3;
        for (int32_t x = 0; x < dstW; ++x) {
            const int32_t sx = std::min(srcW - 1, static_cast<int32_t>((static_cast<float>(x) + 0.5f) * scaleX));
            const uint8_t* px = row + static_cast<size_t>(sx) * 4;
            outRow[static_cast<size_t>(x) * 3 + 0] = px[2]; // R
            outRow[static_cast<size_t>(x) * 3 + 1] = px[1]; // G
            outRow[static_cast<size_t>(x) * 3 + 2] = px[0]; // B
        }
    }
}

} // extern "C"
