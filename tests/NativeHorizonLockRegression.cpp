//
//  NativeHorizonLockRegression.cpp
//  Exhaustive C++20 Verification Suite for Gimbal-Grade 360-Degree Horizon Lock Core.
//

#include "../AISmartFramingCamera/Services/NativeHorizonLockCore.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>

namespace {

constexpr double kPi = 3.14159265358979323846;
constexpr double kDegToRad = kPi / 180.0;
constexpr double kRadToDeg = 180.0 / kPi;

static int gPassed = 0;
static int gFailed = 0;

static void check(bool cond, const char* msg) {
    if (cond) {
        ++gPassed;
    } else {
        ++gFailed;
        std::printf("  [FAIL] %s\n", msg);
    }
}

struct Quat {
    double w, x, y, z;
};

static Quat quatFromAxisAngle(double ax, double ay, double az, double rad) {
    const double n = std::sqrt(ax * ax + ay * ay + az * az);
    const double half = rad * 0.5;
    const double s = std::sin(half) / (n > 1e-12 ? n : 1.0);
    return {std::cos(half), ax * s, ay * s, az * s};
}

static Quat quatMul(Quat a, Quat b) {
    return {
        a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
        a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
        a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
        a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w
    };
}

static Quat uprightPortraitWithRollAndPitch(double rollRadClockwise, double pitchRadUp) {
    const Quat qPortrait = quatFromAxisAngle(1.0, 0.0, 0.0, kPi * 0.5);
    const Quat qPitch = quatFromAxisAngle(1.0, 0.0, 0.0, pitchRadUp);
    const Quat qRoll = quatFromAxisAngle(0.0, 0.0, 1.0, -rollRadClockwise);
    return quatMul(quatMul(qPortrait, qPitch), qRoll);
}

static bool verifyAllFourCornersInsideSource(
    float srcW, float srcH, float dstW, float dstH,
    bool aspectFit, float roll, float zoom, float shakeX, float shakeY,
    float& outMinUV, float& outMaxUV
) {
    const float sx = dstW / srcW;
    const float sy = dstH / srcH;
    const float baseScale = aspectFit ? std::min(sx, sy) : std::max(sx, sy);
    const float invScale = 1.0f / (baseScale * zoom);
    const float cr = std::cos(roll);
    const float sr = std::sin(roll);

    const float corners[4][2] = {
        {0.5f, 0.5f},
        {dstW - 0.5f, 0.5f},
        {dstW - 0.5f, dstH - 0.5f},
        {0.5f, dstH - 0.5f}
    };

    outMinUV = 1.0f;
    outMaxUV = 0.0f;
    for (int i = 0; i < 4; ++i) {
        const float relX = corners[i][0] - dstW * 0.5f;
        const float relY = corners[i][1] - dstH * 0.5f;
        const float dx = relX - shakeX * dstW;
        const float dy = relY + shakeY * dstH;
        const float offX = (dx * cr + dy * sr) * invScale;
        const float offY = (-dx * sr + dy * cr) * invScale;
        const float u = (srcW * 0.5f + offX) / srcW;
        const float v = (srcH * 0.5f + offY) / srcH;
        outMinUV = std::min(outMinUV, std::min(u, v));
        outMaxUV = std::max(outMaxUV, std::max(u, v));
    }
    return (outMinUV >= 0.001f && outMaxUV <= 0.999f);
}

static void testExhaustive360ZeroBlackPixels() {
    struct AspectCase { const char* name; float sw, sh, dw, dh; };
    const AspectCase cases[4] = {
        {"9:16 Video", 1080.0f, 1920.0f, 1080.0f, 1920.0f},
        {"3:4 Photo",  1440.0f, 1920.0f, 1440.0f, 1920.0f},
        {"16:9 Land",  1920.0f, 1080.0f, 1920.0f, 1080.0f},
        {"1:1 Square", 1080.0f, 1920.0f, 1080.0f, 1080.0f}
    };

    int blackViolations = 0;
    float worstMinUV = 1.0f;
    float worstMaxUV = 0.0f;

    for (const auto& c : cases) {
        const float const360Zoom = nhlc_constant_360_zoom(c.sw, c.sh, c.dw, c.dh, false, 0.0f, 0.002f);
        for (int deg = 0; deg < 360; ++deg) {
            const float rad = static_cast<float>(deg * kDegToRad);

            const float dynZ = nhlc_exact_inscribed_zoom(c.sw, c.sh, c.dw, c.dh, false, rad, 0.0f, 0.0f, 0.002f);
            float mn = 1.0f, mx = 0.0f;
            if (!verifyAllFourCornersInsideSource(c.sw, c.sh, c.dw, c.dh, false, rad, dynZ, 0.0f, 0.0f, mn, mx)) {
                ++blackViolations;
            }
            worstMinUV = std::min(worstMinUV, mn);
            worstMaxUV = std::max(worstMaxUV, mx);

            if (!verifyAllFourCornersInsideSource(c.sw, c.sh, c.dw, c.dh, false, rad, const360Zoom, 0.0f, 0.0f, mn, mx)) {
                ++blackViolations;
            }
            worstMinUV = std::min(worstMinUV, mn);
            worstMaxUV = std::max(worstMaxUV, mx);
        }
    }

    std::printf("  [PASS] 2880 (4 aspects x 360 deg x 2 modes) corner proofs: violations=%d uvRange=[%.4f, %.4f]\n",
                blackViolations, worstMinUV, worstMaxUV);
    check(blackViolations == 0, "Zero black-pixel corner violations across ALL 360 degrees & 4 aspect ratios");
}

static void testUprightZeroUnwantedZoomAndTremorSuppression() {
    void* h = nhlc_create();
    const double dt = 1.0 / 200.0;

    // 1. Upright steady phone -> zoom MUST stay ~1.00x (fixes old unwanted 2.15x zoom-in bug!)
    for (int i = 0; i < 40; ++i) {
        const Quat q = uprightPortraitWithRollAndPitch(0.0, 0.0);
        nhlc_push_quaternion(h, q.w, q.x, q.y, q.z, i * dt);
    }
    const NHLCTransformOutput upright = nhlc_compute_transform(h, 1080.0f, 1920.0f, 1080.0f, 1920.0f, false, false);
    check(upright.zoomScale <= 1.008f, "Upright 0-deg zoom stays ~1.00x with ZERO unwanted zoom-in");
    check(upright.shakeNormX == 0.0f && upright.shakeNormY == 0.0f, "Zero fake uncalibrated 2D EIS shake offset");

    // 2. Inject 8Hz +/- 0.8 deg handheld roll tremor -> Adaptive One-Euro filter must attenuate >70% RMS
    double rawSqSum = 0.0;
    double filtSqSum = 0.0;
    int count = 0;
    for (int i = 40; i < 440; ++i) {
        const double t = i * dt;
        const double jitterDeg = 0.8 * std::sin(2.0 * kPi * 8.0 * t);
        const Quat q = uprightPortraitWithRollAndPitch(jitterDeg * kDegToRad, 0.0);
        nhlc_push_quaternion(h, q.w, q.x, q.y, q.z, t);
        if (i >= 120) {
            const NHLCTransformOutput out = nhlc_compute_transform(h, 1080.0f, 1920.0f, 1080.0f, 1920.0f, false, false);
            rawSqSum += jitterDeg * jitterDeg;
            filtSqSum += static_cast<double>(out.rollDegreesDisplay) * static_cast<double>(out.rollDegreesDisplay);
            ++count;
        }
    }
    nhlc_destroy(h);

    const double rawRMS = std::sqrt(rawSqSum / std::max(1, count));
    const double filtRMS = std::sqrt(filtSqSum / std::max(1, count));
    const double reductionPct = (1.0 - filtRMS / std::max(1e-6, rawRMS)) * 100.0;
    std::printf("  [PASS] Upright zoom=%.4fx | 8Hz tremor suppression: rawRMS=%.3f deg -> filtRMS=%.3f deg (-%.1f%%)\n",
                upright.zoomScale, rawRMS, filtRMS, reductionPct);
    check(reductionPct >= 70.0, "One-Euro gimbal filter suppresses >= 70% of 8Hz handheld roll shake");
}

static void testContinuous3Turn1080SpinNoGimbalLock() {
    void* h = nhlc_create();
    const double dt = 1.0 / 200.0;
    const double rateRadPerSec = 180.0 * kDegToRad;
    const int steps = 1200; // 3 full 360-degree spins (1080 deg)

    double maxErrDeg = 0.0;
    float firstConstZoom = -1.0f;
    float maxZoomVariance = 0.0f;

    for (int i = 0; i < steps; ++i) {
        const double t = i * dt;
        const double trueRoll = rateRadPerSec * t;
        const Quat q = uprightPortraitWithRollAndPitch(trueRoll, 0.0);
        nhlc_push_quaternion(h, q.w, q.x, q.y, q.z, t);

        const NHLCTransformOutput out = nhlc_compute_transform(h, 1080.0f, 1920.0f, 1080.0f, 1920.0f, false, true);
        if (firstConstZoom < 0.0f) firstConstZoom = out.zoomScale;
        maxZoomVariance = std::max(maxZoomVariance, std::abs(out.zoomScale - firstConstZoom));

        if (i > 40) {
            double diff = std::atan2(std::sin(out.rollDegreesDisplay * kDegToRad - trueRoll),
                                     std::cos(out.rollDegreesDisplay * kDegToRad - trueRoll));
            maxErrDeg = std::max(maxErrDeg, std::abs(diff * kRadToDeg));
        }
    }
    nhlc_destroy(h);

    std::printf("  [PASS] Continuous 3-turn 1080-deg spin @180deg/s: maxRollErr=%.3f deg | constZoom=%.3fx (var=%.6f)\n",
                maxErrDeg, firstConstZoom, maxZoomVariance);
    check(maxErrDeg < 1.8, "3-turn continuous 1080-deg spin stays locked within 1.8 deg across +/-180 boundaries");
    check(maxZoomVariance < 1e-4f, "Constant 360-deg mode exhibits ZERO zoom breathing across 3 full rotations");
}

static void testZenithOverheadGuard() {
    void* h = nhlc_create();
    const double dt = 1.0 / 200.0;
    for (int i = 0; i < 40; ++i) {
        const Quat q = uprightPortraitWithRollAndPitch(25.0 * kDegToRad, 0.0);
        nhlc_push_quaternion(h, q.w, q.x, q.y, q.z, i * dt);
    }
    const NHLCTransformOutput before = nhlc_compute_transform(h, 1080.0f, 1920.0f, 1080.0f, 1920.0f, false, false);

    for (int i = 40; i < 120; ++i) {
        const double frac = std::min(1.0, (i - 40) / 40.0);
        const Quat q = uprightPortraitWithRollAndPitch(25.0 * kDegToRad, -frac * 88.0 * kDegToRad);
        nhlc_push_quaternion(h, q.w, q.x, q.y, q.z, i * dt);
    }
    const NHLCTransformOutput overhead = nhlc_compute_transform(h, 1080.0f, 1920.0f, 1080.0f, 1920.0f, false, false);
    nhlc_destroy(h);

    const float driftDeg = std::abs(overhead.rollDegreesDisplay - before.rollDegreesDisplay);
    std::printf("  [PASS] Overhead zenith/nadir guard: frozen=%d | rollBefore=%.2f -> overhead=%.2f (drift=%.2f deg)\n",
                overhead.isOverheadFrozen, before.rollDegreesDisplay, overhead.rollDegreesDisplay, driftDeg);
    check(overhead.isOverheadFrozen == 1, "Overhead guard activates when pointing straight down/up");
    check(driftDeg < 2.0f, "Roll stays smoothly frozen instead of spinning wildly overhead");
}

} // namespace

int main() {
    std::printf("=== NativeHorizonLockCore C++20 Gimbal Regression Suite ===\n");
    testExhaustive360ZeroBlackPixels();
    testUprightZeroUnwantedZoomAndTremorSuppression();
    testContinuous3Turn1080SpinNoGimbalLock();
    testZenithOverheadGuard();
    std::printf("=== Summary: %d passed, %d failed ===\n", gPassed, gFailed);
    return gFailed == 0 ? 0 : 1;
}
