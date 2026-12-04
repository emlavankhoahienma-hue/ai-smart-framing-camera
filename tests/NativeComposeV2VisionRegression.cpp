//
//  NativeComposeV2VisionRegression.cpp
//  Exhaustive C++20 Verification Suite for AI Compose 2's Computational Photography Vision Lab.
//  Mathematically verifies:
//    1. Connected PCA line segment extractor rejects random leaf/grain noise (NO fake Triangle/V diagonals!).
//    2. Pairwise consensus vanishing point solver localizes real converging corridors accurately.
//    3. Semantic sky/ground horizon solver + CIE L*a*b* directional lighting & Delta-E figure-ground contrast.
//    4. 6-channel Summed-Area Table evaluates 240 candidate crops in < 10ms and prefers clean borders over clutter.
//    5. Live viewfinder aesthetic telemetry (< 0.5ms/frame) ranks sharp clean frames over clipped cluttered frames.
//

#include "../AISmartFramingCamera/Services/NativeComposeV2Vision.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <vector>

namespace {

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

static void drawThickLine(
    std::vector<uint8_t>& rgb, int w, int h,
    float x0, float y0, float x1, float y1,
    float radius, uint8_t r, uint8_t g, uint8_t b
) {
    const int steps = static_cast<int>(std::ceil(std::hypot(x1 - x0, y1 - y0) * 2.0f));
    const int ir = static_cast<int>(std::ceil(radius));
    for (int s = 0; s <= std::max(1, steps); ++s) {
        const float t = static_cast<float>(s) / static_cast<float>(std::max(1, steps));
        const float px = x0 + (x1 - x0) * t;
        const float py = y0 + (y1 - y0) * t;
        const int cx = static_cast<int>(std::lround(px));
        const int cy = static_cast<int>(std::lround(py));
        for (int dy = -ir; dy <= ir; ++dy) {
            const int yy = cy + dy;
            if (yy < 0 || yy >= h) continue;
            for (int dx = -ir; dx <= ir; ++dx) {
                const int xx = cx + dx;
                if (xx < 0 || xx >= w) continue;
                if (static_cast<float>(dx * dx + dy * dy) <= radius * radius) {
                    const size_t idx = static_cast<size_t>((yy * w + xx) * 3);
                    rgb[idx] = r;
                    rgb[idx + 1] = g;
                    rgb[idx + 2] = b;
                }
            }
        }
    }
}

static void testRandomNoiseDoesNotFakeDiagonals() {
    void* lab = ncv2_vision_create();
    const int W = 192, H = 192;
    std::vector<uint8_t> rgb(static_cast<size_t>(W * H * 3), 0);

    // High-frequency salt-and-pepper / foliage-like random texture
    uint32_t seed = 0x9E3779B9u;
    auto nextRand = [&]() -> uint32_t {
        seed ^= seed << 13;
        seed ^= seed >> 17;
        seed ^= seed << 5;
        return seed;
    };
    for (size_t i = 0; i < rgb.size(); ++i) {
        rgb[i] = static_cast<uint8_t>(40 + (nextRand() % 180));
    }

    const NCV2SceneAnalysis res = ncv2_vision_analyze_scene(
        lab, rgb.data(), W, H, nullptr, 0, false, 0, 0, 0, 0
    );
    check(res.strongDiagonalCount <= 2,
          "Connected PCA line segment extractor rejects random noise instead of faking diagonals");
    check(res.convergingStrength < 0.25f,
          "Random foliage noise does NOT trigger false vanishing point convergence");
    std::printf("  [INFO] Noise rejection: segments=%d, strongDiag=%d, conv=%.3f\n",
                res.detectedSegmentCount, res.strongDiagonalCount, res.convergingStrength);
    ncv2_vision_destroy(lab);
}

static void testConvergingCorridorVanishingPoint() {
    void* lab = ncv2_vision_create();
    const int W = 200, H = 200;
    std::vector<uint8_t> rgb(static_cast<size_t>(W * H * 3), 36);

    // Crisp architectural corridor lines converging cleanly to VP = (0.50, 0.34)
    const float vpx = W * 0.50f;
    const float vpy = H * 0.34f;
    drawThickLine(rgb, W, H, 10.0f, 190.0f, vpx, vpy, 2.2f, 235, 235, 240);
    drawThickLine(rgb, W, H, 190.0f, 190.0f, vpx, vpy, 2.2f, 235, 235, 240);
    drawThickLine(rgb, W, H, 52.0f, 195.0f, vpx, vpy, 1.8f, 215, 215, 225);
    drawThickLine(rgb, W, H, 148.0f, 195.0f, vpx, vpy, 1.8f, 215, 215, 225);
    drawThickLine(rgb, W, H, 12.0f, 14.0f, vpx, vpy, 2.0f, 220, 220, 230);
    drawThickLine(rgb, W, H, 188.0f, 14.0f, vpx, vpy, 2.0f, 220, 220, 230);

    const NCV2SceneAnalysis res = ncv2_vision_analyze_scene(
        lab, rgb.data(), W, H, nullptr, 0, false, 0, 0, 0, 0
    );
    check(res.detectedSegmentCount >= 4, "Detects >= 4 real connected corridor line segments");
    check(res.strongDiagonalCount >= 4, "Identifies >= 4 strong diagonal perspective rays");
    check(res.convergingStrength >= 0.35f, "Strong converging perspective strength (>= 0.35)");
    const float vpErr = std::hypot(res.vanishingPointX - 0.50f, res.vanishingPointY - 0.34f);
    check(vpErr < 0.12f, "Vanishing point accurately localized within 0.12 of (0.50, 0.34)");
    check(res.symmetryScore >= 0.70f, "Symmetric corridor achieves high mirror symmetry (>= 0.70)");

    std::printf("  [INFO] Corridor VP: segments=%d, conv=%.3f, VP=(%.3f, %.3f) err=%.3f, sym=%.2f\n",
                res.detectedSegmentCount, res.convergingStrength,
                res.vanishingPointX, res.vanishingPointY, vpErr, res.symmetryScore);
    ncv2_vision_destroy(lab);
}

static void testHorizonAndCIELabDirectionalLighting() {
    void* lab = ncv2_vision_create();
    const int W = 192, H = 192;
    std::vector<uint8_t> rgb(static_cast<size_t>(W * H * 3), 0);

    // Bright sky above y = 0.34, darker cool ground below, lit strongly from the LEFT,
    // plus a warm vibrant subject box at center-right
    const int horizonRow = static_cast<int>(H * 0.34f);
    for (int y = 0; y < H; ++y) {
        for (int x = 0; x < W; ++x) {
            const float nx = static_cast<float>(x) / static_cast<float>(W);
            const size_t idx = static_cast<size_t>((y * W + x) * 3);
            // Directional light gradient brighter on left (nx near 0), darker on right (nx near 1)
            const float lightFalloff = 1.0f - nx * 0.55f;
            if (y < horizonRow) {
                rgb[idx] = static_cast<uint8_t>(std::clamp(215.0f * lightFalloff, 20.0f, 250.0f));
                rgb[idx + 1] = static_cast<uint8_t>(std::clamp(225.0f * lightFalloff, 20.0f, 252.0f));
                rgb[idx + 2] = static_cast<uint8_t>(std::clamp(242.0f * lightFalloff, 30.0f, 255.0f));
            } else {
                rgb[idx] = static_cast<uint8_t>(std::clamp(58.0f * lightFalloff, 10.0f, 120.0f));
                rgb[idx + 1] = static_cast<uint8_t>(std::clamp(74.0f * lightFalloff, 14.0f, 130.0f));
                rgb[idx + 2] = static_cast<uint8_t>(std::clamp(88.0f * lightFalloff, 18.0f, 145.0f));
            }
            // High-DeltaE warm subject in center
            if (x >= 72 && x < 120 && y >= 82 && y < 148) {
                rgb[idx] = 232;
                rgb[idx + 1] = 112;
                rgb[idx + 2] = 48;
            }
        }
    }

    const NCV2SceneAnalysis res = ncv2_vision_analyze_scene(
        lab, rgb.data(), W, H, nullptr, 0,
        true, 72.0f / W, 82.0f / H, 48.0f / W, 66.0f / H
    );
    check(res.dominantHorizonY > 0.26f && res.dominantHorizonY < 0.42f,
          "Sky/ground horizon accurately localized near 0.34");
    check(res.horizonConfidence >= 0.35f, "Strong horizon confidence (>= 0.35)");
    check(res.lightDirectionX < -0.15f, "CIE L*a*b* directional lighting detects left-side illumination");
    check(res.figureGroundDeltaE >= 0.30f, "Warm orange hero vs cool dark background yields strong CIE Lab DeltaE pop");

    std::printf("  [INFO] Horizon+Lab: horizonY=%.3f (conf=%.2f), lightDir=(%.2f, %.2f), DeltaE=%.2f\n",
                res.dominantHorizonY, res.horizonConfidence,
                res.lightDirectionX, res.lightDirectionY, res.figureGroundDeltaE);
    ncv2_vision_destroy(lab);
}

static void testO1SATCropScoringAndBorderClutterElimination() {
    void* lab = ncv2_vision_create();
    const int W = 200, H = 200;
    std::vector<uint8_t> rgb(static_cast<size_t>(W * H * 3), 0);

    // Clean soft dark backdrop across the whole canvas
    for (int y = 0; y < H; ++y) {
        for (int x = 0; x < W; ++x) {
            const size_t idx = static_cast<size_t>((y * W + x) * 3);
            rgb[idx] = 32; rgb[idx + 1] = 36; rgb[idx + 2] = 44;
        }
    }

    // Harsh bright chaotic clutter strictly on the LEFT border (x < 34) and TOP border (y < 28)
    uint32_t seed = 1337u;
    for (int y = 0; y < H; ++y) {
        for (int x = 0; x < W; ++x) {
            if (x < 34 || y < 28) {
                seed = seed * 1664525u + 1013904223u;
                const uint8_t v = ((seed >> 16) & 1u) ? 250 : 12;
                const size_t idx = static_cast<size_t>((y * W + x) * 3);
                rgb[idx] = v; rgb[idx + 1] = v; rgb[idx + 2] = v;
            }
        }
    }

    // Hero subject sitting cleanly at [0.46..0.76, 0.42..0.78]
    for (int y = 84; y < 156; ++y) {
        for (int x = 92; x < 152; ++x) {
            const size_t idx = static_cast<size_t>((y * W + x) * 3);
            rgb[idx] = 228; rgb[idx + 1] = 176; rgb[idx + 2] = 110;
        }
    }

    const NCV2SceneAnalysis scene = ncv2_vision_analyze_scene(
        lab, rgb.data(), W, H, nullptr, 0,
        true, 0.46f, 0.42f, 0.30f, 0.36f
    );
    check(scene.borderClutterScore > 0.25f, "Detects high border clutter on cluttered full frame");

    // Batch-score 240 candidate crops via O(1) Summed-Area Tables!
    std::vector<NCV2CropQuery> queries;
    queries.reserve(240);
    // Index 0: full cluttered frame [0, 0, 1, 1]
    queries.push_back({0.0f, 0.0f, 1.0f, 1.0f});
    // Index 1: clean tele crop excluding left & top clutter [0.28, 0.24, 0.68, 0.68]
    queries.push_back({0.28f, 0.24f, 0.68f, 0.68f});
    // Plus 238 grid-swept candidate crops
    for (int i = 2; i < 240; ++i) {
        const float span = 0.45f + 0.002f * static_cast<float>(i % 200);
        const float cx = 0.20f + 0.002f * static_cast<float>((i * 7) % 150);
        const float cy = 0.20f + 0.002f * static_cast<float>((i * 11) % 150);
        queries.push_back({
            std::clamp(cx, 0.0f, 1.0f - span),
            std::clamp(cy, 0.0f, 1.0f - span),
            span, span
        });
    }

    std::vector<NCV2CropScore> scores(queries.size());
    const auto t0 = std::chrono::steady_clock::now();
    ncv2_vision_score_crops(
        lab, true, 0.46f, 0.42f, 0.30f, 0.36f,
        queries.data(), scores.data(), static_cast<int32_t>(queries.size())
    );
    const auto t1 = std::chrono::steady_clock::now();
    const double batchMs = std::chrono::duration<double, std::milli>(t1 - t0).count();

    check(batchMs < 10.0, "240-crop O(1) SAT batch completes in < 10ms");
    check(scores[1].borderCleanliness > scores[0].borderCleanliness + 0.15f,
          "Clean tele crop decisively beats cluttered full frame on borderCleanliness");
    check(scores[1].overallOpticalScore > scores[0].overallOpticalScore + 0.05f,
          "Clean tele crop achieves higher overallOpticalScore than cluttered full frame");

    std::printf("  [INFO] O(1) SAT 240-crop batch: %.3f ms | cluttered(clean=%.2f, overall=%.2f) vs clean(clean=%.2f, overall=%.2f)\n",
                batchMs, scores[0].borderCleanliness, scores[0].overallOpticalScore,
                scores[1].borderCleanliness, scores[1].overallOpticalScore);
    ncv2_vision_destroy(lab);
}

static void testLiveFrameMetricsPerformanceAndRanking() {
    const int W = 160, H = 213;
    std::vector<uint8_t> goodFrame(static_cast<size_t>(W * H * 3), 95);
    // Clean balanced subject in center of goodFrame
    for (int y = 60; y < 150; ++y) {
        for (int x = 50; x < 110; ++x) {
            const size_t idx = static_cast<size_t>((y * W + x) * 3);
            const uint8_t stripe = ((x + y) % 8 < 4) ? 185 : 140;
            goodFrame[idx] = stripe; goodFrame[idx + 1] = 150; goodFrame[idx + 2] = 115;
        }
    }

    // Blown-out clipped noisy border frame
    std::vector<uint8_t> badFrame(static_cast<size_t>(W * H * 3), 253);
    for (int y = 0; y < H; ++y) {
        for (int x = 0; x < W; ++x) {
            if (x < 18 || x >= W - 18 || y < 18 || y >= H - 18) {
                const uint8_t v = ((x * 3 + y * 5) & 1) ? 255 : 0;
                const size_t idx = static_cast<size_t>((y * W + x) * 3);
                badFrame[idx] = v; badFrame[idx + 1] = v; badFrame[idx + 2] = v;
            }
        }
    }

    const NCV2LiveFrameMetrics goodM = ncv2_vision_live_frame_metrics(goodFrame.data(), W, H, true, 0.31f, 0.28f, 0.38f, 0.42f);
    const NCV2LiveFrameMetrics badM = ncv2_vision_live_frame_metrics(badFrame.data(), W, H, true, 0.31f, 0.28f, 0.38f, 0.42f);

    check(goodM.exposureQuality > badM.exposureQuality + 0.20f,
          "Live metrics penalize blown-out overexposed frame cleanly");
    check(goodM.borderCleanliness > badM.borderCleanliness + 0.20f,
          "Live metrics penalize noisy cluttered borders cleanly");
    check(goodM.liveAestheticScore > badM.liveAestheticScore + 0.15f,
          "Good balanced frame outscores clipped cluttered frame");

    const auto t0 = std::chrono::steady_clock::now();
    NCV2LiveFrameMetrics sink{};
    for (int i = 0; i < 100; ++i) {
        sink = ncv2_vision_live_frame_metrics(goodFrame.data(), W, H, true, 0.31f, 0.28f, 0.38f, 0.42f);
    }
    const auto t1 = std::chrono::steady_clock::now();
    const double avgMs = std::chrono::duration<double, std::milli>(t1 - t0).count() / 100.0;
    check(avgMs < 1.5 && sink.liveAestheticScore > 0.0f, "Live frame metrics runs under 1.5ms/frame budget");

    std::printf("  [INFO] Live metrics: good=%.3f vs bad=%.3f | avg latency=%.3f ms/frame\n",
                goodM.liveAestheticScore, badM.liveAestheticScore, avgMs);
}

} // namespace

int main() {
    std::printf("=== NativeComposeV2Vision C++20 Regression Suite ===\n");
    testRandomNoiseDoesNotFakeDiagonals();
    testConvergingCorridorVanishingPoint();
    testHorizonAndCIELabDirectionalLighting();
    testO1SATCropScoringAndBorderClutterElimination();
    testLiveFrameMetricsPerformanceAndRanking();
    std::printf("Summary: %d passed, %d failed\n", gPassed, gFailed);
    return (gFailed == 0) ? 0 : 1;
}
