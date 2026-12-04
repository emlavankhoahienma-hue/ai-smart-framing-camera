//
//  NativeHorizonLockCore.cpp
//  AISmartFramingCamera
//
//  C++20 360-Degree Quaternion Horizon Lock + Gyro Phase-Lead + High-Pass 2D Micro-EIS
//  + Mathematically Exact 4-Corner Inscribed Crop Solver (Zero Black Pixels at 0..360 deg).
//

#include "NativeHorizonLockCore.h"

#include <algorithm>
#include <cmath>

namespace {

constexpr double kPi = 3.14159265358979323846;
constexpr double kTwoPi = 6.28318530717958647692;
constexpr double kRadToDeg = 180.0 / kPi;
constexpr float kDefaultUVMargin = 0.004f; // Leaves >= 2-4px cushion for 4x4 Catmull-Rom Bicubic taps
constexpr float kMaxEISShiftNorm = 0.022f; // ±2.2% bounded 2D micro-EIS tremor compensation

inline double clampd(double v, double lo, double hi) {
    return v < lo ? lo : (v > hi ? hi : v);
}

inline float clampf(float v, float lo, float hi) {
    return v < lo ? lo : (v > hi ? hi : v);
}

inline double wrapPi(double a) {
    while (a > kPi) a -= kTwoPi;
    while (a < -kPi) a += kTwoPi;
    return a;
}

inline double smoothstep(double edge0, double edge1, double x) {
    const double t = clampd((x - edge0) / std::max(1e-9, edge1 - edge0), 0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
}

struct Quat {
    double w, x, y, z;
};

inline Quat quatNormalize(Quat q) {
    const double n = std::sqrt(q.w * q.w + q.x * q.x + q.y * q.y + q.z * q.z);
    if (n < 1e-12) return {1.0, 0.0, 0.0, 0.0};
    const double inv = 1.0 / n;
    return {q.w * inv, q.x * inv, q.y * inv, q.z * inv};
}

inline Quat quatConj(Quat q) {
    return {q.w, -q.x, -q.y, -q.z};
}

inline Quat quatMul(Quat a, Quat b) {
    return {
        a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
        a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
        a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
        a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w
    };
}

/// Rotates vector (vx, vy, vz) by unit quaternion `q`.
inline void quatRotate(Quat q, double vx, double vy, double vz, double& ox, double& oy, double& oz) {
    const double tx = 2.0 * (q.y * vz - q.z * vy);
    const double ty = 2.0 * (q.z * vx - q.x * vz);
    const double tz = 2.0 * (q.x * vy - q.y * vx);
    ox = vx + q.w * tx + (q.y * tz - q.z * ty);
    oy = vy + q.w * ty + (q.z * tx - q.x * tz);
    oz = vz + q.w * tz + (q.x * ty - q.y * tx);
}

/// Computes exact baseScale matching `UnifiedMetalColorEngine.swift` (`L125-129`).
inline float computeBaseScale(float srcW, float srcH, float dstW, float dstH, bool isVideoAspectFit) {
    const float sx = dstW / std::max(1.0f, srcW);
    const float sy = dstH / std::max(1.0f, srcH);
    return isVideoAspectFit ? std::min(sx, sy) : std::max(sx, sy);
}

/// Evaluates exact minimum zoom scale so all 4 corners of destination rect map inside `[margin, 1-margin]^2`.
/// Matches `UnifiedMetalColorEngine.computeSourceUV` (`L1134-1152`) identically:
///   dx = rel.x - shakeNormX * dstW
///   dy = rel.y + shakeNormY * dstH
///   srcOffset = (dx * cos(roll) + dy * sin(roll), -dx * sin(roll) + dy * cos(roll)) / (baseScale * zoom)
///   srcUV = 0.5 + srcOffset / (srcW, srcH)
float computeExactInscribedZoom(
    float srcW,
    float srcH,
    float dstW,
    float dstH,
    bool isVideoAspectFit,
    float rollRadians,
    float shakeNormX,
    float shakeNormY,
    float uvMargin
) {
    const float safeSrcW = std::max(1.0f, srcW);
    const float safeSrcH = std::max(1.0f, srcH);
    const float safeDstW = std::max(1.0f, dstW);
    const float safeDstH = std::max(1.0f, dstH);
    const float baseScale = std::max(1e-5f, computeBaseScale(safeSrcW, safeSrcH, safeDstW, safeDstH, isVideoAspectFit));

    const float halfLimitX = std::max(0.05f, 0.5f - clampf(uvMargin, 0.0f, 0.15f)) * safeSrcW * baseScale;
    const float halfLimitY = std::max(0.05f, 0.5f - clampf(uvMargin, 0.0f, 0.15f)) * safeSrcH * baseScale;

    const float halfDstW = safeDstW * 0.5f;
    const float halfDstH = safeDstH * 0.5f;
    const float shiftX = shakeNormX * safeDstW;
    const float shiftY = shakeNormY * safeDstH;

    const float cr = std::cos(rollRadians);
    const float sr = std::sin(rollRadians);

    const float cornerRelX[4] = {-halfDstW,  halfDstW,  halfDstW, -halfDstW};
    const float cornerRelY[4] = {-halfDstH, -halfDstH,  halfDstH,  halfDstH};

    float requiredZoom = 1.0f;
    for (int i = 0; i < 4; ++i) {
        const float dx = cornerRelX[i] - shiftX;
        const float dy = cornerRelY[i] + shiftY;
        const float rx = std::abs(dx * cr + dy * sr);
        const float ry = std::abs(-dx * sr + dy * cr);
        const float zx = rx / halfLimitX;
        const float zy = ry / halfLimitY;
        requiredZoom = std::max(requiredZoom, std::max(zx, zy));
    }
    // 0.3% numerical safety guard so FP32 rounding in Metal shader never touches out-of-bounds
    return requiredZoom * 1.003f;
}

/// Computes worst-case inscribed zoom across ALL angles [0, 2*pi) for breathing-free 360-degree lock.
float computeConstant360Zoom(
    float srcW,
    float srcH,
    float dstW,
    float dstH,
    bool isVideoAspectFit,
    float maxShakeNorm,
    float uvMargin
) {
    const float safeSrcW = std::max(1.0f, srcW);
    const float safeSrcH = std::max(1.0f, srcH);
    const float safeDstW = std::max(1.0f, dstW);
    const float safeDstH = std::max(1.0f, dstH);
    const float baseScale = std::max(1e-5f, computeBaseScale(safeSrcW, safeSrcH, safeDstW, safeDstH, isVideoAspectFit));

    // Any corner has maximum radial distance R_max = hypot(halfDstW + maxShiftX, halfDstH + maxShiftY).
    // Rotating a point at radius R_max through all angles reaches peak x = R_max and peak y = R_max.
    // The tightest inscribed bound across ALL angles [0, 2*pi) is exact:
    const float halfLimitX = std::max(0.05f, 0.5f - clampf(uvMargin, 0.0f, 0.15f)) * safeSrcW * baseScale;
    const float halfLimitY = std::max(0.05f, 0.5f - clampf(uvMargin, 0.0f, 0.15f)) * safeSrcH * baseScale;
    const float maxR = std::hypot(safeDstW * (0.5f + maxShakeNorm), safeDstH * (0.5f + maxShakeNorm));
    const float z = maxR / std::min(halfLimitX, halfLimitY);
    return std::max(1.0f, z * 1.003f);
}

struct HorizonLockCore {
    bool hasSample = false;
    Quat prevQuat{1.0, 0.0, 0.0, 0.0};
    double prevTimestamp = 0.0;

    // 360-degree seamless fused roll angle [-pi, +pi]
    double fusedRoll = 0.0;
    double smoothedOmegaZ = 0.0;
    bool overheadFrozen = false;

    // High-pass 2D Micro-EIS state (pitch/yaw hand tremor damping)
    double eisPosX = 0.0;
    double eisPosY = 0.0;

    // Smooth adaptive zoom follower (fast attack so 0 black corners on sudden twist, gentle release)
    float smoothedAdaptiveZoom = 1.02f;
    bool hasZoomInit = false;

    void reset() {
        hasSample = false;
        prevQuat = {1.0, 0.0, 0.0, 0.0};
        prevTimestamp = 0.0;
        fusedRoll = 0.0;
        smoothedOmegaZ = 0.0;
        overheadFrozen = false;
        eisPosX = 0.0;
        eisPosY = 0.0;
        smoothedAdaptiveZoom = 1.02f;
        hasZoomInit = false;
    }

    void pushQuaternion(double qw, double qx, double qy, double qz, double ts) {
        const Quat q = quatNormalize({qw, qx, qy, qz});

        // 1. Project World UP (0, 0, 1) into Device frame using q^-1 (deviceToWorld^-1 = worldToDevice)
        double ux = 0.0, uy = 1.0, uz = 0.0;
        quatRotate(quatConj(q), 0.0, 0.0, 1.0, ux, uy, uz);

        // Horizontal gravity projection magnitude; approaches 0 when pointing straight up/down (zenith/nadir)
        const double horizMag = std::hypot(ux, uy);
        const double gravityWeight = smoothstep(0.18, 0.45, horizMag);
        overheadFrozen = (horizMag < 0.24);

        // Gravity-aligned roll angle matching UnifiedMetalColorEngine sign convention:
        // Upright portrait: u = (0, +1, 0) => atan2(0, 1) = 0
        // Clockwise tilt (top leans right): u_x < 0, u_y > 0 => atan2(-u_x, u_y) > 0
        const double gravityRoll = (horizMag > 1e-4) ? std::atan2(-ux, uy) : fusedRoll;

        if (!hasSample) {
            prevQuat = q;
            prevTimestamp = ts;
            fusedRoll = gravityRoll;
            smoothedOmegaZ = 0.0;
            eisPosX = 0.0;
            eisPosY = 0.0;
            hasSample = true;
            return;
        }

        const double dt = clampd(ts - prevTimestamp, 1.0 / 400.0, 0.05);

        // 2. Exact 3-axis angular velocity in device frame from consecutive quaternions: dq = qPrev^-1 * qCurr
        Quat dq = quatMul(quatConj(prevQuat), q);
        if (dq.w < 0.0) {
            dq.w = -dq.w; dq.x = -dq.x; dq.y = -dq.y; dq.z = -dq.z;
        }
        const double vNorm = std::sqrt(dq.x * dq.x + dq.y * dq.y + dq.z * dq.z);
        double omegaX = 0.0, omegaY = 0.0, omegaZ = 0.0;
        if (vNorm > 1e-9) {
            const double angle = 2.0 * std::atan2(vNorm, dq.w);
            const double rate = angle / (dt * vNorm);
            omegaX = dq.x * rate;
            omegaY = dq.y * rate;
            omegaZ = dq.z * rate;
        }
        prevQuat = q;
        prevTimestamp = ts;

        // 3. Seamless 360-degree Gyro + Gravity Complementary Fusion (zero gimbal lock, zero ±180 jump)
        // Right-handed device axes (+X right, +Y up, +Z out of screen): clockwise roll has omegaZ < 0,
        // so dRoll = -omegaZ * dt.
        const double gyroRollRate = -omegaZ;
        smoothedOmegaZ = smoothedOmegaZ * 0.72 + gyroRollRate * 0.28;

        double predictedRoll = wrapPi(fusedRoll + gyroRollRate * dt);
        if (gravityWeight > 1e-4) {
            const double err = wrapPi(gravityRoll - predictedRoll);
            // Fast convergence when error is noticeable, silky drift-free lock when steady
            const double alphaG = clampd(gravityWeight * (0.045 + 0.14 * std::abs(err)), 0.0, 0.42);
            predictedRoll = wrapPi(predictedRoll + alphaG * err);
        }
        fusedRoll = predictedRoll;

        // 4. High-Pass 2D Micro-EIS (suppresses 2–12Hz hand/walking jitter while passing intentional pans)
        // Integrate gyro pitch/yaw angular rate and decay cleanly with high-pass time constant (~0.18s)
        const double decay = std::exp(-dt / 0.18);
        const double gainXY = 0.22; // Radians -> normalized viewport offset scale
        eisPosX = clampd((eisPosX + omegaY * dt * gainXY) * decay, -static_cast<double>(kMaxEISShiftNorm), static_cast<double>(kMaxEISShiftNorm));
        eisPosY = clampd((eisPosY - omegaX * dt * gainXY) * decay, -static_cast<double>(kMaxEISShiftNorm), static_cast<double>(kMaxEISShiftNorm));
    }

    NHLCTransformOutput computeTransform(
        float srcW,
        float srcH,
        float dstW,
        float dstH,
        bool isVideoAspectFit,
        bool constantCircle360
    ) {
        // 16ms phase-lead prediction compensates display/capture pipeline latency during rapid wrist twists
        const double leadRad = clampd(smoothedOmegaZ * 0.016, -0.10, 0.10);
        const float outRoll = static_cast<float>(wrapPi(fusedRoll + (overheadFrozen ? 0.0 : leadRad)));

        // Rotate EIS offset into level display coordinates
        const float shakeX = clampf(static_cast<float>(eisPosX), -kMaxEISShiftNorm, kMaxEISShiftNorm);
        const float shakeY = clampf(static_cast<float>(eisPosY), -kMaxEISShiftNorm, kMaxEISShiftNorm);

        const float exactMinZoom = computeExactInscribedZoom(
            srcW, srcH, dstW, dstH, isVideoAspectFit,
            outRoll, shakeX, shakeY, kDefaultUVMargin
        );

        float finalZoom;
        if (constantCircle360) {
            // Samsung S26 Ultra-style zero-breathing 360-degree full-circle lock:
            // Constant inscribed zoom so spinning 0..360 deg never pumps zoom in/out AND has 0 black pixels!
            const float const360 = computeConstant360Zoom(
                srcW, srcH, dstW, dstH, isVideoAspectFit,
                kMaxEISShiftNorm, kDefaultUVMargin
            );
            finalZoom = std::max(const360, exactMinZoom);
            smoothedAdaptiveZoom = finalZoom;
            hasZoomInit = true;
        } else {
            // Single-lens Adaptive Zero-Black Lock:
            // Instant upward attack (zoom >= exactMinZoom ALWAYS -> 0 black pixels even on sudden flicks!)
            // + smooth relaxed zoom-out when returning upright.
            if (!hasZoomInit) {
                smoothedAdaptiveZoom = exactMinZoom;
                hasZoomInit = true;
            } else if (exactMinZoom >= smoothedAdaptiveZoom) {
                smoothedAdaptiveZoom = exactMinZoom;
            } else {
                smoothedAdaptiveZoom = std::max(exactMinZoom, smoothedAdaptiveZoom * 0.94f + exactMinZoom * 0.06f);
            }
            finalZoom = smoothedAdaptiveZoom;
        }

        return NHLCTransformOutput{
            outRoll,
            finalZoom,
            shakeX,
            shakeY,
            static_cast<float>(fusedRoll * kRadToDeg),
            overheadFrozen ? 1 : 0
        };
    }
};

} // namespace

extern "C" {

void* nhlc_create(void) {
    return new HorizonLockCore();
}

void nhlc_destroy(void* handle) {
    delete static_cast<HorizonLockCore*>(handle);
}

void nhlc_reset(void* handle) {
    if (!handle) return;
    static_cast<HorizonLockCore*>(handle)->reset();
}

void nhlc_push_quaternion(
    void* handle,
    double qw,
    double qx,
    double qy,
    double qz,
    double timestampSec
) {
    if (!handle) return;
    static_cast<HorizonLockCore*>(handle)->pushQuaternion(qw, qx, qy, qz, timestampSec);
}

NHLCTransformOutput nhlc_compute_transform(
    void* handle,
    float srcW,
    float srcH,
    float dstW,
    float dstH,
    bool isVideoAspectFit,
    bool constantCircle360
) {
    if (!handle) {
        return NHLCTransformOutput{0.0f, 1.0f, 0.0f, 0.0f, 0.0f, 0};
    }
    return static_cast<HorizonLockCore*>(handle)->computeTransform(
        srcW, srcH, dstW, dstH, isVideoAspectFit, constantCircle360
    );
}

float nhlc_exact_inscribed_zoom(
    float srcW,
    float srcH,
    float dstW,
    float dstH,
    bool isVideoAspectFit,
    float rollRadians,
    float shakeNormX,
    float shakeNormY,
    float uvMargin
) {
    return computeExactInscribedZoom(
        srcW, srcH, dstW, dstH, isVideoAspectFit,
        rollRadians, shakeNormX, shakeNormY, uvMargin
    );
}

float nhlc_constant_360_zoom(
    float srcW,
    float srcH,
    float dstW,
    float dstH,
    bool isVideoAspectFit,
    float maxShakeNorm,
    float uvMargin
) {
    return computeConstant360Zoom(
        srcW, srcH, dstW, dstH, isVideoAspectFit,
        maxShakeNorm, uvMargin
    );
}

} // extern "C"
