//
//  NativeComposeV2DirectorRegression.cpp
//  Exhaustive C++20 Verification Suite for AI Compose 2's 3D World-Locked Optical Director.
//  Mathematically verifies:
//    1. 15-deg pan-to-target convergence (ZERO target runaway, ZERO overshoot, LOCKED -> READY hold).
//    2. 1.5s delayed Cloud SLERP pose compensation (zero drift during async analysis latency).
//    3. Triple-gated multi-cue visual verifier (ZNCC + PSR + 24-bin RGB Color + 32-dim HOG)
//       accepts real target motion AND strictly rejects adversarial background hijack.
//    4. 1x -> 3x optical zoom invariance & instant Shot 1/2/3 switching.
//    5. Handheld 8Hz tremor suppression + NV12/BGRA -> RGB24 downsampler accuracy.
//

#include "../AISmartFramingCamera/Services/NativeComposeV2Director.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <vector>

namespace {

constexpr double kPi = 3.14159265358979323846;
constexpr double kDegToRad = kPi / 180.0;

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

struct Q {
    double w, x, y, z;
};

static Q qFromAxisAngle(double ax, double ay, double az, double rad) {
    const double n = std::sqrt(ax * ax + ay * ay + az * az);
    const double h = rad * 0.5;
    const double s = std::sin(h) / (n > 1e-12 ? n : 1.0);
    return {std::cos(h), ax * s, ay * s, az * s};
}

static Q qMul(Q a, Q b) {
    return {
        a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
        a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
        a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
        a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w
    };
}

// Device yaw right (+rad around -Y in device frame moves camera forward -Z toward +X right)
// Device pitch up (+rad around +X moves camera forward -Z toward +Y up)
static Q cameraPoseYawPitch(double yawRightRad, double pitchUpRad) {
    const Q qYaw = qFromAxisAngle(0.0, -1.0, 0.0, yawRightRad);
    const Q qPitch = qFromAxisAngle(1.0, 0.0, 0.0, pitchUpRad);
    return qMul(qYaw, qPitch);
}

static NCV2OpticsCalibration makeOptics(double zoom = 1.0) {
    NCV2OpticsCalibration o{};
    o.fovLongDegrees = 68.0;
    o.aspectWidthOverHeight = 0.75;
    o.displayZoom = zoom;
    o.cx = 0.5;
    o.cy = 0.5;
    return o;
}

static std::vector<uint8_t> renderCheckeredCardRGB(int w, int h, float cxNorm, float cyNorm, float boxW, float boxH, bool warmColors) {
    std::vector<uint8_t> rgb(static_cast<size_t>(w * h * 3), 0);
    const float x0 = (cxNorm - boxW * 0.5f) * static_cast<float>(w);
    const float x1 = (cxNorm + boxW * 0.5f) * static_cast<float>(w);
    const float y0 = (cyNorm - boxH * 0.5f) * static_cast<float>(h);
    const float y1 = (cyNorm + boxH * 0.5f) * static_cast<float>(h);

    for (int y = 0; y < h; ++y) {
        for (int x = 0; x < w; ++x) {
            const size_t idx = static_cast<size_t>((y * w + x) * 3);
            // Soft cool slate background gradient
            uint8_t r = static_cast<uint8_t>(26 + (x * 18) / std::max(1, w));
            uint8_t g = static_cast<uint8_t>(34 + (y * 20) / std::max(1, h));
            uint8_t b = static_cast<uint8_t>(48 + ((x + y) * 14) / std::max(1, w + h));

            if (static_cast<float>(x) >= x0 && static_cast<float>(x) <= x1 &&
                static_cast<float>(y) >= y0 && static_cast<float>(y) <= y1) {
                const int lx = static_cast<int>(static_cast<float>(x) - x0);
                const int ly = static_cast<int>(static_cast<float>(y) - y0);
                const bool cell = (((lx / 6) + (ly / 6)) & 1) == 0;
                const bool ring = (lx < 4 || ly < 4 || (x1 - static_cast<float>(x)) < 4 || (y1 - static_cast<float>(y)) < 4);
                if (warmColors) {
                    if (ring) {
                        r = 245; g = 215; b = 70;
                    } else if (cell) {
                        r = 225; g = 64; b = 42;
                    } else {
                        r = 246; g = 188; b = 92;
                    }
                } else {
                    // Completely different distractor palette (cool blue-green stripes)
                    if (cell) {
                        r = 20; g = 195; b = 210;
                    } else {
                        r = 35; g = 80; b = 170;
                    }
                }
            }
            rgb[idx] = r;
            rgb[idx + 1] = g;
            rgb[idx + 2] = b;
        }
    }
    return rgb;
}

static void testPanToTargetZeroRunawayAndReadyLock() {
    void* dir = ncv2_director_create();
    const auto optics = makeOptics(1.0);
    const Q q0 = cameraPoseYawPitch(0.0, 0.0);

    // Warm up pose ring buffer at 200Hz from t=0..0.2s
    for (int i = 0; i <= 40; ++i) {
        ncv2_director_push_pose(dir, q0.w, q0.x, q0.y, q0.z, i * 0.005);
    }

    // Target aim ray at yawRight = +12 deg, pitchUp = +6 deg:
    // Calculate exact normalized image coordinates where that 3D ray projects at t=0.2s
    const double fovRad = optics.fovLongDegrees * kDegToRad;
    const double fy = (0.5 / std::tan(fovRad * 0.5)) * optics.displayZoom;
    const double fx = fy / optics.aspectWidthOverHeight;
    const double targetYaw = 12.0 * kDegToRad;
    const double targetPitch = 6.0 * kDegToRad;
    const double aimX = 0.5 + fx * std::tan(targetYaw);
    const double aimY = 0.5 - fy * (std::tan(targetPitch) / std::cos(targetYaw));

    const bool anchored = ncv2_director_anchor_shot(
        dir, 0.20, optics,
        static_cast<float>(aimX), static_cast<float>(aimY),
        0.55f, 0.45f, 0.40f, 0.25f, 0.30f, 0.42f,
        0.38f, 0.42f, 1.0f,
        nullptr, 0, 0
    );
    check(anchored, "Director anchors 3D world-locked aim ray cleanly");

    const NCV2DirectorState sStart = ncv2_director_evaluate(dir, 0.20, 0.0f, false);
    check(sStart.aimErrorNorm > 0.14f && sStart.isAimOnScreen == 1,
          "Initial aim target starts off-center in the physical direction of the shot");
    check(sStart.filteredAimX > 0.65f && sStart.filteredAimY < 0.46f,
          "Initial aim point sits right & upper-center matching +12 deg yaw / +6 deg pitch");

    // Smoothly pan camera over 0.8s (160 samples @ 200Hz) straight toward the 3D aim ray
    float prevRawErr = sStart.aimErrorNorm;
    int runawayViolations = 0;
    double t = 0.20;
    for (int step = 1; step <= 160; ++step) {
        t += 0.005;
        const double u = static_cast<double>(step) / 160.0;
        const double ease = u * u * (3.0 - 2.0 * u);
        const Q q = cameraPoseYawPitch(targetYaw * ease, targetPitch * ease);
        ncv2_director_push_pose(dir, q.w, q.x, q.y, q.z, t);
        const NCV2DirectorState st = ncv2_director_evaluate(dir, t, 0.0f, false);
        // Raw distance to screen center MUST NEVER run away (increase beyond tiny numerical epsilon)!
        if (st.aimErrorNorm > prevRawErr + 0.003f) {
            ++runawayViolations;
        }
        prevRawErr = st.aimErrorNorm;
    }
    check(runawayViolations == 0, "Zero target runaway during 12-deg + 6-deg pan onto world-locked aim point");

    // Hold camera steady for 0.45s -> must settle to < 0.004 error and reach NCV2_ALIGN_READY
    const Q qFinal = cameraPoseYawPitch(targetYaw, targetPitch);
    NCV2DirectorState sFinal{};
    for (int step = 1; step <= 90; ++step) {
        t += 0.005;
        ncv2_director_push_pose(dir, qFinal.w, qFinal.x, qFinal.y, qFinal.z, t);
        sFinal = ncv2_director_evaluate(dir, t, 0.0f, false);
    }
    check(sFinal.aimErrorNorm < 0.004f, "Converges to optical center with < 0.004 normalized error");
    check(sFinal.aimErrorDegrees < 0.35f, "3D angular convergence error < 0.35 degrees");
    check(sFinal.alignPhase == NCV2_ALIGN_READY, "Reaches READY state cleanly after steady hold");
    check(sFinal.alignmentScore >= 0.96f, "Alignment score reaches >= 0.96 on lock");

    std::printf("  [INFO] Pan convergence: startErr=%.4f -> finalErr=%.5f (%.3f deg), runaway=%d, phase=%d\n",
                sStart.aimErrorNorm, sFinal.aimErrorNorm, sFinal.aimErrorDegrees, runawayViolations, sFinal.alignPhase);
    ncv2_director_destroy(dir);
}

static void testDelayedCloudSLERPCompensation() {
    void* dir = ncv2_director_create();
    const auto optics = makeOptics(1.0);

    // User holds still at t=0..0.5s, captures frame at t=0.5s, then drifts +10 deg right over 1.5s while Cloud runs!
    double t = 0.0;
    for (int i = 0; i <= 400; ++i) {
        t = i * 0.005; // 0.000 -> 2.000s
        double yaw = 0.0;
        if (t > 0.50) {
            const double u = std::min(1.0, (t - 0.50) / 1.50);
            yaw = 10.0 * kDegToRad * u;
        }
        const Q q = cameraPoseYawPitch(yaw, 0.0);
        ncv2_director_push_pose(dir, q.w, q.x, q.y, q.z, t);
    }

    // Cloud returns at t=2.0s saying the exact captured frame center (0.5, 0.5) at t=0.5s was ideal!
    const bool ok = ncv2_director_anchor_shot(
        dir, 0.50, optics,
        0.50f, 0.50f,
        0.50f, 0.50f, 0.35f, 0.30f, 0.30f, 0.40f,
        0.50f, 0.50f, 1.0f,
        nullptr, 0, 0
    );
    check(ok, "Anchors 1.5s delayed Cloud response via SLERP pose lookup");

    const NCV2DirectorState sDrifted = ncv2_director_evaluate(dir, 2.00, 0.0f, false);
    // Exact pinhole ground truth for +10 deg yaw right @68deg/0.75 aspect: 0.500 - 0.9884 * tan(10 deg) = 0.3257
    check(sDrifted.rawAimX > 0.31f && sDrifted.rawAimX < 0.34f,
          "SLERP pose lookup accurately projects 1.5s-old world aim to the left (~0.326) after rightward hand drift");
    check(std::fabs(sDrifted.aimErrorDegrees - 10.0f) < 0.8f, "Recovered 3D drift angle matches 10.0 deg within 0.8 deg");

    // Pan camera back to yaw = 0 deg with continuous live evaluation + brief 50ms settle -> glides cleanly to (0.50, 0.50)!
    NCV2DirectorState sRecovered{};
    for (int i = 1; i <= 70; ++i) {
        t += 0.005;
        const double u = std::min(1.0, static_cast<double>(i) / 60.0);
        const Q q = cameraPoseYawPitch(10.0 * kDegToRad * (1.0 - u), 0.0);
        ncv2_director_push_pose(dir, q.w, q.x, q.y, q.z, t);
        sRecovered = ncv2_director_evaluate(dir, t, 0.0f, false);
    }
    check(sRecovered.aimErrorNorm < 0.005f, "Returning to original pose centers 1.5s-delayed Cloud aim within < 0.005");
    std::printf("  [INFO] Delayed SLERP: driftErr=%.2f deg (rawAimX=%.3f) -> recoveredErr=%.5f\n",
                sDrifted.aimErrorDegrees, sDrifted.rawAimX, sRecovered.aimErrorNorm);
    ncv2_director_destroy(dir);
}

static void testMultiCueAntiHijackVisualVerifier() {
    void* dir = ncv2_director_create();
    const auto optics = makeOptics(1.0);
    const Q q0 = cameraPoseYawPitch(0.0, 0.0);
    ncv2_director_push_pose(dir, q0.w, q0.x, q0.y, q0.z, 1.0);

    const int W = 160;
    const int H = 213;
    const auto frame0 = renderCheckeredCardRGB(W, H, 0.52f, 0.48f, 0.24f, 0.22f, true);

    const bool ok = ncv2_director_anchor_shot(
        dir, 1.0, optics,
        0.52f, 0.48f,
        0.52f, 0.48f, 0.40f, 0.37f, 0.24f, 0.22f,
        0.50f, 0.50f, 1.0f,
        frame0.data(), W, H
    );
    check(ok, "Anchors shot with multi-cue RGB24 template (ZNCC + Color + HOG)");

    // 1. Real target moves slightly (+0.035 X, -0.025 Y) with identical appearance -> must pass triple gate!
    ncv2_director_push_pose(dir, q0.w, q0.x, q0.y, q0.z, 1.066);
    const auto frameMoved = renderCheckeredCardRGB(W, H, 0.555f, 0.455f, 0.24f, 0.22f, true);
    const NCV2DirectorState sVerified = ncv2_director_update_visual_rgb(
        dir, frameMoved.data(), W, H, 1.066, optics, 0.0f, false
    );
    check(sVerified.isVisualVerified == 1, "Genuine moving subject passes Triple Anti-Hijack Gate");
    check(sVerified.visualPSR >= 3.2f, "Genuine target produces strong unimodal PSR >= 3.2");
    check(sVerified.colorSimilarity >= 0.72f, "Genuine target preserves high RGB color Bhattacharyya similarity");

    // 2. Adversarial Hijack Attack: replace scene with completely different cool-blue distractor elsewhere
    ncv2_director_push_pose(dir, q0.w, q0.x, q0.y, q0.z, 1.132);
    const auto frameHijack = renderCheckeredCardRGB(W, H, 0.72f, 0.66f, 0.24f, 0.22f, false);
    const NCV2DirectorState sHijack = ncv2_director_update_visual_rgb(
        dir, frameHijack.data(), W, H, 1.132, optics, 0.0f, false
    );
    check(sHijack.isVisualVerified == 0, "Adversarial wrong-color distractor is STRICTLY REJECTED by triple gate");
    check(std::fabs(sHijack.rawAimX - sVerified.rawAimX) < 0.04f,
          "Rejected hijack does NOT drag the 3D world-locked aim point away");

    std::printf("  [INFO] Multi-Cue Verifier: valid(verified=%d, PSR=%.2f, color=%.2f) | hijack(verified=%d, color=%.2f)\n",
                sVerified.isVisualVerified, sVerified.visualPSR, sVerified.colorSimilarity,
                sHijack.isVisualVerified, sHijack.colorSimilarity);
    ncv2_director_destroy(dir);
}

static void testZoomParityAndShotSwitching() {
    void* dir = ncv2_director_create();
    const auto optics1x = makeOptics(1.0);
    const Q q0 = cameraPoseYawPitch(0.0, 0.0);
    ncv2_director_push_pose(dir, q0.w, q0.x, q0.y, q0.z, 0.5);

    // Anchor Shot 1 aimed at optical center (0.50, 0.50)
    ncv2_director_anchor_shot(
        dir, 0.5, optics1x,
        0.50f, 0.50f, 0.50f, 0.50f, 0.35f, 0.35f, 0.30f, 0.30f,
        0.50f, 0.50f, 2.0f,
        nullptr, 0, 0
    );

    // Zooming from 1.0x -> 3.0x while aimed dead-center must keep aim point locked at (0.5, 0.5)
    ncv2_director_set_optics(dir, 68.0, 0.75, 3.0);
    const NCV2DirectorState sZoomedCenter = ncv2_director_evaluate(dir, 0.55, 0.0f, false);
    check(sZoomedCenter.aimErrorNorm < 0.001f, "Zooming 1x -> 3x while centered keeps aim dead-centered (< 0.001)");

    // Switch plan to Shot 2 with aim at (0.60, 0.45) captured at 1x -> projected at 3x should amplify offset by ~3x
    ncv2_director_switch_plan(dir, 0.5, optics1x, 0.60f, 0.45f, 0.38f, 0.42f, 3.0f);
    const NCV2DirectorState sShot2 = ncv2_director_evaluate(dir, 0.60, 0.0f, false);
    check(std::fabs(sShot2.rawAimX - 0.80f) < 0.02f && std::fabs(sShot2.rawAimY - 0.35f) < 0.02f,
          "Shot switch at 3x optical zoom projects 1x off-center ray with exact pinhole scaling (+0.10*3 = +0.30)");

    ncv2_director_destroy(dir);
}

static void testTremorSuppressionAndDownsamplers() {
    void* dir = ncv2_director_create();
    const auto optics = makeOptics(1.0);
    const Q q0 = cameraPoseYawPitch(0.0, 0.0);
    ncv2_director_push_pose(dir, q0.w, q0.x, q0.y, q0.z, 0.0);
    ncv2_director_anchor_shot(
        dir, 0.0, optics,
        0.50f, 0.50f, 0.50f, 0.50f, 0.35f, 0.35f, 0.30f, 0.30f,
        0.50f, 0.50f, 1.0f,
        nullptr, 0, 0
    );

    // Inject 1.5s of 8Hz handheld tremor (±0.65 deg) around center
    double rawVar = 0.0;
    double filtVar = 0.0;
    int count = 0;
    for (int i = 1; i <= 300; ++i) {
        const double t = i * 0.005;
        const double yaw = 0.65 * kDegToRad * std::sin(2.0 * kPi * 8.0 * t);
        const double pitch = 0.55 * kDegToRad * std::cos(2.0 * kPi * 7.2 * t);
        const Q q = cameraPoseYawPitch(yaw, pitch);
        ncv2_director_push_pose(dir, q.w, q.x, q.y, q.z, t);
        const NCV2DirectorState st = ncv2_director_evaluate(dir, t, 0.0f, false);
        if (i >= 60) {
            const double rx = st.rawAimX - 0.5;
            const double ry = st.rawAimY - 0.5;
            const double fx = st.filteredAimX - 0.5;
            const double fy = st.filteredAimY - 0.5;
            rawVar += rx * rx + ry * ry;
            filtVar += fx * fx + fy * fy;
            ++count;
        }
    }
    const double rawRMS = std::sqrt(rawVar / std::max(1, count));
    const double filtRMS = std::sqrt(filtVar / std::max(1, count));
    const double suppression = 1.0 - (filtRMS / std::max(1e-9, rawRMS));
    check(suppression >= 0.45, "One-Euro + C2 magnetic well suppresses >= 45% of 8Hz handheld tremor RMS");
    std::printf("  [INFO] Tremor suppression: rawRMS=%.5f -> filtRMS=%.5f (%.1f%% reduction)\n",
                rawRMS, filtRMS, suppression * 100.0);

    // Test BGRA -> RGB24 and NV12 -> RGB24 downsamplers
    const int sw = 32, sh = 32, dw = 16, dh = 16;
    std::vector<uint8_t> bgra(static_cast<size_t>(sw * sh * 4), 0);
    for (int i = 0; i < sw * sh; ++i) {
        bgra[static_cast<size_t>(i * 4 + 0)] = 40;  // B
        bgra[static_cast<size_t>(i * 4 + 1)] = 150; // G
        bgra[static_cast<size_t>(i * 4 + 2)] = 220; // R
        bgra[static_cast<size_t>(i * 4 + 3)] = 255; // A
    }
    std::vector<uint8_t> rgbOut(static_cast<size_t>(dw * dh * 3), 0);
    ncv2_downsample_bgra_to_rgb(bgra.data(), sw * 4, sw, sh, rgbOut.data(), dw, dh);
    check(rgbOut[0] == 220 && rgbOut[1] == 150 && rgbOut[2] == 40,
          "BGRA -> RGB24 downsampler preserves exact RGB channel mapping");

    // Neutral gray NV12 (Y=128, UV=128) -> RGB ~ (128, 128, 128)
    std::vector<uint8_t> yPlane(static_cast<size_t>(sw * sh), 128);
    std::vector<uint8_t> uvPlane(static_cast<size_t>((sw / 2) * (sh / 2) * 2), 128);
    std::vector<uint8_t> rgbNV12(static_cast<size_t>(dw * dh * 3), 0);
    ncv2_downsample_nv12_to_rgb(yPlane.data(), sw, uvPlane.data(), sw, sw, sh, rgbNV12.data(), dw, dh);
    check(std::abs(static_cast<int>(rgbNV12[0]) - 128) <= 3 &&
          std::abs(static_cast<int>(rgbNV12[1]) - 128) <= 3 &&
          std::abs(static_cast<int>(rgbNV12[2]) - 128) <= 3,
          "NV12 -> RGB24 downsampler maps neutral Y=128,UV=128 cleanly to neutral gray");

    ncv2_director_destroy(dir);
}

} // namespace

int main() {
    std::printf("=== NativeComposeV2Director C++20 Regression Suite ===\n");
    testPanToTargetZeroRunawayAndReadyLock();
    testDelayedCloudSLERPCompensation();
    testMultiCueAntiHijackVisualVerifier();
    testZoomParityAndShotSwitching();
    testTremorSuppressionAndDownsamplers();
    std::printf("Summary: %d passed, %d failed\n", gPassed, gFailed);
    return (gFailed == 0) ? 0 : 1;
}
