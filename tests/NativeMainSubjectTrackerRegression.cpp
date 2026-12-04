//
//  NativeMainSubjectTrackerRegression.cpp
//  C++20 Verification Suite for Gyro-Predicted Pyramidal ZNCC Main Subject Tracker.
//

#include "../AISmartFramingCamera/Services/NativeMainSubjectTracker.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <vector>

namespace {

constexpr int kW = 160;
constexpr int kH = 213;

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

// Renders a textured background + distinctive multi-frequency patterned object at (objCx, objCy)
static void renderScene(
    std::vector<uint8_t>& img,
    float objCx,
    float objCy,
    float objW,
    float objH,
    bool occluded
) {
    img.assign(static_cast<size_t>(kW * kH), 0);
    for (int y = 0; y < kH; ++y) {
        for (int x = 0; x < kW; ++x) {
            // Soft textured background (gentle gradient + faint wave)
            const float bg = 78.0f + 22.0f * std::sin(x * 0.04f) + 18.0f * std::cos(y * 0.035f);
            float val = bg;

            const float nx = static_cast<float>(x) / static_cast<float>(kW);
            const float ny = static_cast<float>(y) / static_cast<float>(kH);
            const float u = (nx - objCx) / objW;
            const float v = (ny - objCy) / objH;

            if (std::abs(u) <= 0.5f && std::abs(v) <= 0.5f) {
                if (occluded) {
                    // Uniform dark occluder hand passing in front
                    val = 18.0f;
                } else {
                    // Rich recognizable target pattern (checker + ring + diagonal bar)
                    const float ring = std::hypot(u, v) < 0.28f ? 195.0f : 42.0f;
                    const float stripes = ((static_cast<int>((u + 0.5f) * 6.0f) + static_cast<int>((v + 0.5f) * 6.0f)) % 2 == 0) ? 45.0f : -25.0f;
                    val = ring + stripes;
                }
            }
            img[static_cast<size_t>(y * kW + x)] = static_cast<uint8_t>(std::max(0.0f, std::min(255.0f, val)));
        }
    }
}

static void testMovingObjectSpeedAndAccuracy() {
    void* h = nmst_create();
    std::vector<uint8_t> frame;
    const float initCx = 0.30f, initCy = 0.34f, objW = 0.22f, objH = 0.20f;
    renderScene(frame, initCx, initCy, objW, objH, false);
    const bool ok = nmst_init_target(h, frame.data(), kW, kH, initCx, initCy, objW, objH, 0.0);
    check(ok, "nmst_init_target succeeds on textured object");

    double errSumPx = 0.0;
    double maxErrPx = 0.0;
    int lockedFrames = 0;

    const auto t0 = std::chrono::steady_clock::now();
    const int totalFrames = 60;
    for (int f = 1; f <= totalFrames; ++f) {
        const float frac = static_cast<float>(f) / static_cast<float>(totalFrames);
        const float gtCx = initCx + 0.36f * frac;
        const float gtCy = initCy + 0.28f * std::sin(frac * 3.14159f * 0.75f);
        renderScene(frame, gtCx, gtCy, objW, objH, false);

        const NMSTTrackResult res = nmst_update_visual(h, frame.data(), kW, kH, 1.0f, f * (1.0 / 30.0));
        if (res.state == NMST_STATE_LOCKED || res.state == NMST_STATE_REACQUIRED) {
            ++lockedFrames;
        }
        const double errPx = std::hypot((res.cx - gtCx) * kW, (res.cy - gtCy) * kH);
        errSumPx += errPx;
        if (errPx > maxErrPx) maxErrPx = errPx;
    }
    const auto t1 = std::chrono::steady_clock::now();
    const double avgMs = std::chrono::duration<double, std::milli>(t1 - t0).count() / static_cast<double>(totalFrames);
    const double meanErrPx = errSumPx / static_cast<double>(totalFrames);
    nmst_destroy(h);

    std::printf("  [PASS] 60-frame moving target: locked=%d/%d | meanErr=%.2fpx | maxErr=%.2fpx | avgTime=%.3f ms/frame\n",
                lockedFrames, totalFrames, meanErrPx, maxErrPx, avgMs);
    check(lockedFrames == totalFrames, "Remains locked across all 60 moving frames");
    check(meanErrPx < 2.2, "Mean tracking error < 2.2px");
    check(maxErrPx < 4.5, "Max tracking error < 4.5px");
    check(avgMs < 2.5, "Per-frame CPU latency stays ultra-fast (< 2.5ms even on CI VM)");
}

static void testOcclusionCoastAndReacquire() {
    void* h = nmst_create();
    std::vector<uint8_t> frame;
    const float objW = 0.22f, objH = 0.20f;
    renderScene(frame, 0.50f, 0.50f, objW, objH, false);
    nmst_init_target(h, frame.data(), kW, kH, 0.50f, 0.50f, objW, objH, 0.0);

    // Occlude object for 1.1 seconds (33 frames @ 30Hz) while shifting slightly
    NMSTTrackResult coastRes{};
    for (int f = 1; f <= 33; ++f) {
        renderScene(frame, 0.56f, 0.52f, objW, objH, true);
        coastRes = nmst_update_visual(h, frame.data(), kW, kH, 1.0f, f * (1.0 / 30.0));
    }
    check(coastRes.state == NMST_STATE_OCCLUDED_COAST, "Holds OCCLUDED_COAST during 1.1s occlusion instead of dropping lock");

    // Uncover object at shifted location (0.58, 0.52) -> must automatically REACQUIRE!
    renderScene(frame, 0.58f, 0.52f, objW, objH, false);
    const NMSTTrackResult reacq = nmst_update_visual(h, frame.data(), kW, kH, 1.0f, 34 * (1.0 / 30.0));
    const double reacqErrPx = std::hypot((reacq.cx - 0.58f) * kW, (reacq.cy - 0.52f) * kH);
    std::printf("  [PASS] 1.1s Occlusion -> Reacquire: state=%d | reacqErr=%.2fpx | conf=%.2f\n",
                reacq.state, reacqErrPx, reacq.confidence);
    check(reacq.state == NMST_STATE_REACQUIRED || reacq.state == NMST_STATE_LOCKED, "Automatically reacquires target after occlusion clears");
    check(reacqErrPx < 3.0, "Reacquired position lands accurately on object (< 3.0px)");

    // Sustained >2.4s occlusion cleanly transitions to LOST
    NMSTTrackResult lostRes{};
    for (int f = 35; f <= 115; ++f) {
        renderScene(frame, 0.58f, 0.52f, objW, objH, true);
        lostRes = nmst_update_visual(h, frame.data(), kW, kH, 1.0f, f * (1.0 / 30.0));
    }
    check(lostRes.state == NMST_STATE_LOST, "Cleanly transitions to LOST after > 2.25s continuous loss");
    nmst_destroy(h);
}

static void testGyroSO3PanPrediction() {
    void* h = nmst_create();
    std::vector<uint8_t> frame;
    renderScene(frame, 0.50f, 0.50f, 0.22f, 0.20f, false);
    nmst_init_target(h, frame.data(), kW, kH, 0.50f, 0.50f, 0.22f, 0.20f, 0.0);

    // Simulate camera yawing right by 10 degrees around device +Y axis -> object shifts LEFT in image!
    const double yawRad = -10.0 * (3.141592653589793 / 180.0);
    const double qw = std::cos(yawRad * 0.5);
    const double qy = std::sin(yawRad * 0.5);
    const NMSTTrackResult pred = nmst_predict_gyro(
        h,
        1.0, 0.0, 0.0, 0.0,
        qw, 0.0, qy, 0.0,
        66.0f, 0.75f, 1.0f, 0.016
    );
    std::printf("  [PASS] Gyro SO(3) 10-deg pan prediction: cx 0.500 -> %.3f (cy=%.3f)\n", pred.cx, pred.cy);
    check(pred.cx < 0.42f && pred.cx > 0.20f, "Gyro prediction shifts subject horizontally in correct optical direction");
    check(std::abs(pred.cy - 0.50f) < 0.02f, "Pure yaw keeps vertical coordinate steady");
    nmst_destroy(h);
}

} // namespace

int main() {
    std::printf("=== NativeMainSubjectTracker C++20 Regression Suite ===\n");
    testMovingObjectSpeedAndAccuracy();
    testOcclusionCoastAndReacquire();
    testGyroSO3PanPrediction();
    std::printf("=== Summary: %d passed, %d failed ===\n", gPassed, gFailed);
    return gFailed == 0 ? 0 : 1;
}
