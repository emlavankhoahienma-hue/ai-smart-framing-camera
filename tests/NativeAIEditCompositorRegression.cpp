//
//  NativeAIEditCompositorRegression.cpp
//  AISmartFramingCamera Native C++20 Regression Suite
//
//  Verifies all 5 surgical layers of NativeAIEditCompositor.cpp:
//    0. Context-Aware Smart Crop (mask containment + 48% halo + clean multiple-of-64 AI send size)
//    1. Different AI dimensions + geometric zoom (1.06x) + translation shift (+6px, -4px) recovery
//    2. ZNCC Hallucination / Context Drift Gate (rejects mismatched or blank AI outputs bit-for-bit)
//    3. Boundary YCbCr luminance/chroma matching + smooth 4-level Laplacian pyramid blending
//    4. Bit-exact outside-mask preservation (overflow painting outside mask strictly blocked)
//    5. In-place buffer aliasing safety (`dstCropBGRA == origCropBGRA`)
//

#include "../AISmartFramingCamera/Services/NativeAIEditCompositor.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>

namespace {

int gFailures = 0;

void check(bool cond, const char* msg) {
    if (!cond) {
        std::fprintf(stderr, "FAIL: %s\n", msg);
        ++gFailures;
    } else {
        std::printf("PASS: %s\n", msg);
    }
}

// Rich multi-frequency synthetic photographic scene (non-repeating gradients, checker tiles, warm palette)
std::vector<uint8_t> makePhotographicSceneBGRA(int32_t w, int32_t h) {
    std::vector<uint8_t> buf(static_cast<std::size_t>(w) * static_cast<std::size_t>(h) * 4u);
    for (int32_t y = 0; y < h; ++y) {
        const float ny = static_cast<float>(y) / static_cast<float>(std::max(1, h - 1));
        for (int32_t x = 0; x < w; ++x) {
            const float nx = static_cast<float>(x) / static_cast<float>(std::max(1, w - 1));
            const float wave1 = std::sin(nx * 29.0f) * std::cos(ny * 23.0f);
            const float wave2 = std::sin((nx + ny) * 47.0f) * 0.45f;
            const float grid = ((((x / 20) + (y / 20)) & 1) == 0) ? 0.16f : -0.16f;
            const float baseL = std::clamp(0.48f + 0.18f * nx - 0.12f * ny + 0.14f * wave1 + 0.08f * wave2 + grid, 0.08f, 0.92f);

            const uint8_t r = static_cast<uint8_t>(std::clamp(baseL * 255.0f * 1.06f, 0.0f, 255.0f));
            const uint8_t g = static_cast<uint8_t>(std::clamp(baseL * 255.0f * 0.98f, 0.0f, 255.0f));
            const uint8_t b = static_cast<uint8_t>(std::clamp(baseL * 255.0f * 0.88f, 0.0f, 255.0f));
            const std::size_t idx = (static_cast<std::size_t>(y) * static_cast<std::size_t>(w) + static_cast<std::size_t>(x)) * 4u;
            buf[idx + 0] = b;
            buf[idx + 1] = g;
            buf[idx + 2] = r;
            buf[idx + 3] = 255;
        }
    }
    return buf;
}

std::vector<uint8_t> makeCircularMask(int32_t w, int32_t h, int32_t cx, int32_t cy, int32_t radius) {
    std::vector<uint8_t> mask(static_cast<std::size_t>(w) * static_cast<std::size_t>(h), 0);
    for (int32_t y = 0; y < h; ++y) {
        for (int32_t x = 0; x < w; ++x) {
            const int32_t dx = x - cx;
            const int32_t dy = y - cy;
            if (dx * dx + dy * dy <= radius * radius) {
                mask[static_cast<std::size_t>(y) * static_cast<std::size_t>(w) + static_cast<std::size_t>(x)] = 255;
            }
        }
    }
    return mask;
}

// Simulates an AI model returning a DIFFERENT resolution (`aiW x aiH`) with zoom/shift drift (`trueDX, trueDY, trueSX, trueSY`)
// where the forward mapping from original `(ox, oy)` into AI crop coordinates `(axCrop, ayCrop)` is:
//   axCrop = (ox - cx) * trueSX + cx + trueDX
//   ayCrop = (oy - cy) * trueSY + cy + trueDY
// So sampling `src` at inverse coordinates builds an AI image that has drifted by `(trueDX, trueDY, trueSX, trueSY)`.
std::vector<uint8_t> synthesizeDriftedAIImage(
    const std::vector<uint8_t>& cleanEditedFull,
    int32_t cropW,
    int32_t cropH,
    int32_t aiW,
    int32_t aiH,
    float trueDX,
    float trueDY,
    float trueSX,
    float trueSY,
    float brightnessShift01
) {
    std::vector<uint8_t> ai(static_cast<std::size_t>(aiW) * static_cast<std::size_t>(aiH) * 4u);
    const float cx = static_cast<float>(cropW) * 0.5f;
    const float cy = static_cast<float>(cropH) * 0.5f;
    const float aiToCropX = static_cast<float>(cropW) / static_cast<float>(aiW);
    const float aiToCropY = static_cast<float>(cropH) / static_cast<float>(aiH);

    for (int32_t y = 0; y < aiH; ++y) {
        const float ayCrop = (static_cast<float>(y) + 0.5f) * aiToCropY - 0.5f;
        const float srcY = (ayCrop - cy - trueDY) / trueSY + cy;
        const int32_t sy0 = std::clamp(static_cast<int32_t>(std::floor(srcY)), 0, cropH - 1);
        const int32_t sy1 = std::min(sy0 + 1, cropH - 1);
        const float ty = std::clamp(srcY - static_cast<float>(sy0), 0.0f, 1.0f);

        for (int32_t x = 0; x < aiW; ++x) {
            const float axCrop = (static_cast<float>(x) + 0.5f) * aiToCropX - 0.5f;
            const float srcX = (axCrop - cx - trueDX) / trueSX + cx;
            const int32_t sx0 = std::clamp(static_cast<int32_t>(std::floor(srcX)), 0, cropW - 1);
            const int32_t sx1 = std::min(sx0 + 1, cropW - 1);
            const float tx = std::clamp(srcX - static_cast<float>(sx0), 0.0f, 1.0f);

            const std::size_t p00 = (static_cast<std::size_t>(sy0) * static_cast<std::size_t>(cropW) + static_cast<std::size_t>(sx0)) * 4u;
            const std::size_t p10 = (static_cast<std::size_t>(sy0) * static_cast<std::size_t>(cropW) + static_cast<std::size_t>(sx1)) * 4u;
            const std::size_t p01 = (static_cast<std::size_t>(sy1) * static_cast<std::size_t>(cropW) + static_cast<std::size_t>(sx0)) * 4u;
            const std::size_t p11 = (static_cast<std::size_t>(sy1) * static_cast<std::size_t>(cropW) + static_cast<std::size_t>(sx1)) * 4u;

            const std::size_t outIdx = (static_cast<std::size_t>(y) * static_cast<std::size_t>(aiW) + static_cast<std::size_t>(x)) * 4u;
            for (int32_t c = 0; c < 3; ++c) {
                const float top = static_cast<float>(cleanEditedFull[p00 + static_cast<std::size_t>(c)]) * (1.0f - tx) +
                                  static_cast<float>(cleanEditedFull[p10 + static_cast<std::size_t>(c)]) * tx;
                const float bot = static_cast<float>(cleanEditedFull[p01 + static_cast<std::size_t>(c)]) * (1.0f - tx) +
                                  static_cast<float>(cleanEditedFull[p11 + static_cast<std::size_t>(c)]) * tx;
                const float val = top * (1.0f - ty) + bot * ty + brightnessShift01 * 255.0f;
                ai[outIdx + static_cast<std::size_t>(c)] = static_cast<uint8_t>(std::clamp(std::round(val), 0.0f, 255.0f));
            }
            ai[outIdx + 3] = 255;
        }
    }
    return ai;
}

void testInvalidArgsAndSmartCrop() {
    uint8_t tiny[64] = {};
    NAECSmartCropPlan plan{};
    check(naec_compute_smart_crop(nullptr, 100, 100, 100, 1024, &plan) == 0,
          "smart_crop rejects null mask");
    check(naec_compute_smart_crop(tiny, 8, 8, 8, 1024, &plan) == 0,
          "smart_crop rejects sub-minimum dimensions (<16px)");

    constexpr int32_t imgW = 1200;
    constexpr int32_t imgH = 1600;
    auto mask = makeCircularMask(imgW, imgH, 820, 540, 60);
    const int32_t ok = naec_compute_smart_crop(mask.data(), imgW, imgH, imgW, 1024, &plan);
    std::printf("  [SmartCrop 1200x1600] crop=(%d,%d %dx%d) send=%dx%d cov=%.3f center=(%.2f,%.2f)\n",
                plan.cropX, plan.cropY, plan.cropW, plan.cropH, plan.sendW, plan.sendH,
                plan.maskCoverageFrac, plan.maskCenterNormX, plan.maskCenterNormY);
    check(ok == 1, "smart_crop succeeds on 1200x1600 mask");
    check(plan.cropX <= 760 && (plan.cropX + plan.cropW) >= 880 &&
          plan.cropY <= 480 && (plan.cropY + plan.cropH) >= 600,
          "smart_crop strictly contains entire painted mask with context halo");
    check(plan.cropW > 220 && plan.cropH > 220 && plan.cropW < imgW,
          "smart_crop adds ample context halo while staying strictly smaller than whole image");
    check((plan.sendW % 64) == 0 && (plan.sendH % 64) == 0 &&
          plan.sendW >= 384 && plan.sendW <= 1024 &&
          plan.sendH >= 384 && plan.sendH <= 1024,
          "smart_crop produces clean multiple-of-64 AI send dimensions in [384, 1024]");
}

void testGeometricDriftAlignmentAndColorMatch() {
    constexpr int32_t w = 384;
    constexpr int32_t h = 384;
    const auto bgClean = makePhotographicSceneBGRA(w, h);
    auto origWithObject = bgClean;

    // Place a bright distracting object inside a central 46px circle
    constexpr int32_t cx = w / 2;
    constexpr int32_t cy = h / 2;
    constexpr int32_t rad = 46;
    const auto mask = makeCircularMask(w, h, cx, cy, rad);
    for (int32_t y = 0; y < h; ++y) {
        for (int32_t x = 0; x < w; ++x) {
            const std::size_t idx = static_cast<std::size_t>(y) * static_cast<std::size_t>(w) + static_cast<std::size_t>(x);
            if (mask[idx] > 0) {
                origWithObject[idx * 4u + 0] = 35;
                origWithObject[idx * 4u + 1] = 30;
                origWithObject[idx * 4u + 2] = 235; // bright red distractor
            }
        }
    }

    // Simulate AI erasing the object cleanly (returning `bgClean`), BUT returning:
    // - Different dimensions (320x320 instead of 384x384)
    // - Zoomed by 1.06x and shifted by (+6.0px, -4.5px)
    // - Brightness shifted +0.09 (+23/255 exposure drift)
    constexpr float trueDX = 6.0f;
    constexpr float trueDY = -4.5f;
    constexpr float trueSX = 1.06f;
    constexpr float trueSY = 1.06f;
    const auto aiDrifted = synthesizeDriftedAIImage(
        bgClean, w, h, 320, 320, trueDX, trueDY, trueSX, trueSY, 0.09f
    );

    NAECCompositeParams params{};
    params.minRingNCC = 0.40f;
    params.maxShiftFrac = 0.08f;
    params.maxScaleDeviation = 0.12f;
    params.featherRadiusPx = 10;
    params.enableAlignment = 1;
    params.enableColorMatch = 1;
    params.enableGrainMatch = 1;
    params.isEraseMode = 1;

    std::vector<uint8_t> out(origWithObject.size());
    NAECDiagnostics diag{};
    const int32_t ok = naec_align_and_composite_patch_bgra(
        origWithObject.data(), w, h, w * 4,
        mask.data(), w,
        aiDrifted.data(), 320, 320, 320 * 4,
        &params,
        out.data(), w * 4,
        &diag
    );

    std::printf("  [Drift Recovery] passed=%d ringNCC=%.3f shift=(%.2f,%.2f) [true=%.1f,%.1f] scale=(%.3f,%.3f) [true=%.2f] colorDeltaY=%.3f elapsed=%.1fms\n",
                diag.passedGate, diag.ringNCC, diag.shiftX, diag.shiftY, trueDX, trueDY,
                diag.scaleX, diag.scaleY, trueSX, diag.boundaryColorDeltaY, diag.elapsedMs);

    check(ok == 1 && diag.passedGate == 1, "Drifted & resized AI patch passes geometric registration gate");
    check(diag.ringNCC > 0.88f, "Sub-pixel alignment achieves high ZNCC (>0.88) despite 1.06x scale + shift + resize");
    check(std::fabs(diag.shiftX - trueDX) < 2.2f && std::fabs(diag.shiftY - trueDY) < 2.2f,
          "Recovered translation shift matches true AI shift within 2.2px");
    check(std::fabs(diag.scaleX - trueSX) < 0.025f && std::fabs(diag.scaleY - trueSY) < 0.025f,
          "Recovered scale matches true 1.06x AI zoom drift within 2.5%");

    // Verify center distractor was cleanly erased (matches clean background closely despite +23/255 AI brightness shift!)
    double centerErr = 0.0;
    int64_t centerCnt = 0;
    for (int32_t y = cy - 20; y <= cy + 20; ++y) {
        for (int32_t x = cx - 20; x <= cx + 20; ++x) {
            const std::size_t b = (static_cast<std::size_t>(y) * static_cast<std::size_t>(w) + static_cast<std::size_t>(x)) * 4u;
            centerErr += std::abs(static_cast<int>(out[b + 2]) - static_cast<int>(bgClean[b + 2]));
            ++centerCnt;
        }
    }
    const double meanCenterErr = centerErr / static_cast<double>(std::max<int64_t>(1, centerCnt));
    std::printf("  [Color-Matched Erase Core] meanRedChannelErr=%.2f/255\n", meanCenterErr);
    check(meanCenterErr < 14.0, "Boundary YCbCr compensation restores true exposure inside erased core");

    // Verify bit-exact outside-mask lock (pixels well outside radius + featherR MUST have 0/255 diff!)
    int32_t maxOutsideByteDiff = 0;
    for (int32_t y = 0; y < h; ++y) {
        for (int32_t x = 0; x < w; ++x) {
            const int32_t dx = x - cx;
            const int32_t dy = y - cy;
            if (dx * dx + dy * dy > (rad + 16) * (rad + 16)) {
                const std::size_t b = (static_cast<std::size_t>(y) * static_cast<std::size_t>(w) + static_cast<std::size_t>(x)) * 4u;
                for (int32_t c = 0; c < 4; ++c) {
                    maxOutsideByteDiff = std::max(
                        maxOutsideByteDiff,
                        std::abs(static_cast<int32_t>(out[b + static_cast<std::size_t>(c)]) -
                                 static_cast<int32_t>(origWithObject[b + static_cast<std::size_t>(c)]))
                    );
                }
            }
        }
    }
    check(maxOutsideByteDiff == 0, "Pixels outside feathered mask support are 100% bit-for-bit identical to original");

    // In-place safety check (`dstCropBGRA == origCropBGRA`)
    std::vector<uint8_t> inPlace = origWithObject;
    const int32_t okInPlace = naec_align_and_composite_patch_bgra(
        inPlace.data(), w, h, w * 4,
        mask.data(), w,
        aiDrifted.data(), 320, 320, 320 * 4,
        &params,
        inPlace.data(), w * 4,
        nullptr
    );
    check(okInPlace == 1 && std::memcmp(inPlace.data(), out.data(), out.size()) == 0,
          "In-place compositing output matches separate-buffer output bit-for-bit");
}

void testOverflowBlockingAndHallucinationGates() {
    constexpr int32_t w = 256;
    constexpr int32_t h = 256;
    const auto orig = makePhotographicSceneBGRA(w, h);
    const auto mask = makeCircularMask(w, h, 128, 128, 36);

    // Case A: AI edits inside mask AND accidentally paints bright neon garbage in far corner outside mask
    auto aiOverflow = orig;
    for (int32_t y = 0; y < 32; ++y) {
        for (int32_t x = 0; x < 32; ++x) {
            const std::size_t b = (static_cast<std::size_t>(y) * static_cast<std::size_t>(w) + static_cast<std::size_t>(x)) * 4u;
            aiOverflow[b + 0] = 255;
            aiOverflow[b + 1] = 0;
            aiOverflow[b + 2] = 255;
        }
    }
    NAECCompositeParams params{};
    params.minRingNCC = 0.40f;
    params.maxShiftFrac = 0.06f;
    params.maxScaleDeviation = 0.10f;
    params.featherRadiusPx = 8;
    params.enableAlignment = 1;
    params.enableColorMatch = 1;
    params.enableGrainMatch = 0;
    params.isEraseMode = 0;

    std::vector<uint8_t> outOverflow(orig.size());
    NAECDiagnostics diagOverflow{};
    const int32_t okOv = naec_align_and_composite_patch_bgra(
        orig.data(), w, h, w * 4,
        mask.data(), w,
        aiOverflow.data(), w, h, w * 4,
        &params,
        outOverflow.data(), w * 4,
        &diagOverflow
    );
    int32_t cornerMaxDiff = 0;
    for (int32_t y = 0; y < 32; ++y) {
        for (int32_t x = 0; x < 32; ++x) {
            const std::size_t b = (static_cast<std::size_t>(y) * static_cast<std::size_t>(w) + static_cast<std::size_t>(x)) * 4u;
            for (int32_t c = 0; c < 4; ++c) {
                cornerMaxDiff = std::max(
                    cornerMaxDiff,
                    std::abs(static_cast<int32_t>(outOverflow[b + static_cast<std::size_t>(c)]) -
                             static_cast<int32_t>(orig[b + static_cast<std::size_t>(c)]))
                );
            }
        }
    }
    check(okOv == 1 && diagOverflow.passedGate == 1 && cornerMaxDiff == 0,
          "AI overflow painting outside mask is strictly blocked (0/255 corner leak)");

    // Case B: Completely unrelated hallucinated AI scene (uncorrelated deterministic scene with different geometry/lighting)
    // -> MUST fail ZNCC gate and keep original bit-for-bit!
    std::vector<uint8_t> aiWrong(orig.size());
    for (int32_t y = 0; y < h; ++y) {
        const float ny = static_cast<float>(y) / static_cast<float>(h - 1);
        for (int32_t x = 0; x < w; ++x) {
            const float nx = static_cast<float>(x) / static_cast<float>(w - 1);
            // Distinct non-periodic radial rings + diagonal blobs uncorrelated with orig checker/waves
            const float rDist = std::hypot(nx - 0.25f, ny - 0.72f);
            const float v = std::clamp(0.50f + 0.35f * std::sin(rDist * 37.0f) - 0.22f * nx + 0.18f * ny, 0.05f, 0.95f);
            const uint8_t bVal = static_cast<uint8_t>(std::round(v * 255.0f));
            const std::size_t dstIdx = (static_cast<std::size_t>(y) * static_cast<std::size_t>(w) + static_cast<std::size_t>(x)) * 4u;
            aiWrong[dstIdx + 0] = bVal;
            aiWrong[dstIdx + 1] = bVal;
            aiWrong[dstIdx + 2] = bVal;
            aiWrong[dstIdx + 3] = 255;
        }
    }
    std::vector<uint8_t> outWrong(orig.size());
    NAECDiagnostics diagWrong{};
    const int32_t okWrong = naec_align_and_composite_patch_bgra(
        orig.data(), w, h, w * 4,
        mask.data(), w,
        aiWrong.data(), w, h, w * 4,
        &params,
        outWrong.data(), w * 4,
        &diagWrong
    );
    std::printf("  [Hallucination Gate Wrong Scene] passed=%d ringNCC=%.3f\n", diagWrong.passedGate, diagWrong.ringNCC);
    check(okWrong == 1 && diagWrong.passedGate == 0 &&
          std::memcmp(outWrong.data(), orig.data(), orig.size()) == 0,
          "ZNCC Hallucination Gate rejects totally mismatched AI scene and preserves original bit-for-bit");

    // Case C: Blank solid-black error output from AI on textured photo -> MUST fail ZNCC gate!
    std::vector<uint8_t> aiBlank(orig.size(), 0);
    for (std::size_t i = 3; i < aiBlank.size(); i += 4) aiBlank[i] = 255;
    std::vector<uint8_t> outBlank(orig.size());
    NAECDiagnostics diagBlank{};
    const int32_t okBlank = naec_align_and_composite_patch_bgra(
        orig.data(), w, h, w * 4,
        mask.data(), w,
        aiBlank.data(), w, h, w * 4,
        &params,
        outBlank.data(), w * 4,
        &diagBlank
    );
    std::printf("  [Hallucination Gate Blank Output] passed=%d ringNCC=%.3f\n", diagBlank.passedGate, diagBlank.ringNCC);
    check(okBlank == 1 && diagBlank.passedGate == 0 &&
          std::memcmp(outBlank.data(), orig.data(), orig.size()) == 0,
          "ZNCC Hallucination Gate rejects blank error output and preserves original bit-for-bit");
}

void testHarmonicPrefillAndNoOpDetector() {
    constexpr int32_t w = 256;
    constexpr int32_t h = 256;
    constexpr int32_t cx = 128;
    constexpr int32_t cy = 128;
    constexpr int32_t rad = 38;

    // Smooth beige wall background (slight natural lighting gradient)
    std::vector<uint8_t> cleanWall(static_cast<std::size_t>(w) * static_cast<std::size_t>(h) * 4u);
    for (int32_t y = 0; y < h; ++y) {
        const float ny = static_cast<float>(y) / static_cast<float>(h - 1);
        for (int32_t x = 0; x < w; ++x) {
            const float nx = static_cast<float>(x) / static_cast<float>(w - 1);
            const std::size_t b = (static_cast<std::size_t>(y) * static_cast<std::size_t>(w) + static_cast<std::size_t>(x)) * 4u;
            cleanWall[b + 0] = static_cast<uint8_t>(std::clamp(150.0f + 16.0f * nx - 10.0f * ny, 0.0f, 255.0f));
            cleanWall[b + 1] = static_cast<uint8_t>(std::clamp(174.0f + 16.0f * nx - 10.0f * ny, 0.0f, 255.0f));
            cleanWall[b + 2] = static_cast<uint8_t>(std::clamp(188.0f + 16.0f * nx - 10.0f * ny, 0.0f, 255.0f));
            cleanWall[b + 3] = 255;
        }
    }

    // Place a textured orange/brown object inside the brushed circle
    const auto mask = makeCircularMask(w, h, cx, cy, rad);
    auto origWithPlush = cleanWall;
    for (int32_t y = 0; y < h; ++y) {
        for (int32_t x = 0; x < w; ++x) {
            const std::size_t idx = static_cast<std::size_t>(y) * static_cast<std::size_t>(w) + static_cast<std::size_t>(x);
            if (mask[idx] > 0) {
                const bool stripe = (((x + y) / 8) & 1) == 0;
                origWithPlush[idx * 4u + 0] = stripe ? 32 : 70;
                origWithPlush[idx * 4u + 1] = stripe ? 88 : 42;
                origWithPlush[idx * 4u + 2] = stripe ? 178 : 54;
            }
        }
    }

    // 1. Verify Harmonic Boundary Diffusion Pre-Fill completely obliterates the plush object
    std::vector<uint8_t> prefilled(origWithPlush.size());
    const int32_t okPrefill = naec_prefill_erase_hole_bgra(
        origWithPlush.data(), w, h, w * 4,
        mask.data(), w,
        4,
        prefilled.data(), w * 4
    );
    double fillErr = 0.0;
    int64_t fillCnt = 0;
    int32_t outsideMaxDiff = 0;
    for (int32_t y = 0; y < h; ++y) {
        for (int32_t x = 0; x < w; ++x) {
            const int32_t dx = x - cx;
            const int32_t dy = y - cy;
            const std::size_t b = (static_cast<std::size_t>(y) * static_cast<std::size_t>(w) + static_cast<std::size_t>(x)) * 4u;
            if (dx * dx + dy * dy <= (rad - 4) * (rad - 4)) {
                fillErr += std::abs(static_cast<int32_t>(prefilled[b + 2]) - static_cast<int32_t>(cleanWall[b + 2]));
                ++fillCnt;
            } else if (dx * dx + dy * dy > (rad + 8) * (rad + 8)) {
                for (int32_t c = 0; c < 4; ++c) {
                    outsideMaxDiff = std::max(
                        outsideMaxDiff,
                        std::abs(static_cast<int32_t>(prefilled[b + static_cast<std::size_t>(c)]) -
                                 static_cast<int32_t>(origWithPlush[b + static_cast<std::size_t>(c)]))
                    );
                }
            }
        }
    }
    const double meanFillErr = fillErr / static_cast<double>(std::max<int64_t>(1, fillCnt));
    std::printf("  [Harmonic Pre-Fill] meanRedErr=%.2f/255 outsideMaxDiff=%d\n", meanFillErr, outsideMaxDiff);
    check(okPrefill == 1 && meanFillErr < 8.0, "Harmonic Pre-Fill cleanly obliterates object into natural surrounding wall");
    check(outsideMaxDiff == 0, "Harmonic Pre-Fill keeps exterior pixels 100% bit-exact");

    // 2. Verify Anti-No-Op Detector flags a VAE-jittered un-erased copy as didNotErase=1
    auto aiUnErasedCopy = origWithPlush;
    for (std::size_t i = 0; i < aiUnErasedCopy.size(); i += 4) {
        const int32_t jitter = static_cast<int32_t>(((i / 4) % 9) - 4);
        for (int32_t c = 0; c < 3; ++c) {
            aiUnErasedCopy[i + static_cast<std::size_t>(c)] = static_cast<uint8_t>(
                std::clamp(static_cast<int32_t>(aiUnErasedCopy[i + static_cast<std::size_t>(c)]) + jitter, 0, 255)
            );
        }
    }
    NAECInsideMaskMetrics mNoOp{};
    const int32_t okM1 = naec_measure_inside_mask_change_bgra(
        origWithPlush.data(), aiUnErasedCopy.data(), w, h, w * 4, w * 4, mask.data(), w, &mNoOp
    );
    std::printf("  [Anti-No-Op Un-Erased] didNotErase=%d ncc=%.3f mad=%.3f p90=%.3f std=%.3f\n",
                mNoOp.didNotErase, mNoOp.insideNCC, mNoOp.insideMAD, mNoOp.insideP90Diff, mNoOp.origInsideStd);
    check(okM1 == 1 && mNoOp.didNotErase == 1, "Anti-No-Op Detector catches VAE-re-encoded un-erased object");

    // 3. Verify Anti-No-Op Detector accepts genuinely erased output as didNotErase=0
    NAECInsideMaskMetrics mErased{};
    const int32_t okM2 = naec_measure_inside_mask_change_bgra(
        origWithPlush.data(), prefilled.data(), w, h, w * 4, w * 4, mask.data(), w, &mErased
    );
    std::printf("  [Anti-No-Op Erased] didNotErase=%d ncc=%.3f mad=%.3f p90=%.3f std=%.3f\n",
                mErased.didNotErase, mErased.insideNCC, mErased.insideMAD, mErased.insideP90Diff, mErased.origInsideStd);
    check(okM2 == 1 && mErased.didNotErase == 0, "Anti-No-Op Detector accepts genuinely erased region");

    // 4. Verify Anti-No-Op Detector accepts thin dark wire erased over bright uniform wall (~14% of mask)
    auto origWithWire = cleanWall;
    for (int32_t y = cy - 4; y <= cy + 4; ++y) {
        for (int32_t x = cx - rad; x <= cx + rad; ++x) {
            const std::size_t b = (static_cast<std::size_t>(y) * static_cast<std::size_t>(w) + static_cast<std::size_t>(x)) * 4u;
            origWithWire[b + 0] = 28;
            origWithWire[b + 1] = 28;
            origWithWire[b + 2] = 30;
        }
    }
    NAECInsideMaskMetrics mWire{};
    const int32_t okM3 = naec_measure_inside_mask_change_bgra(
        origWithWire.data(), cleanWall.data(), w, h, w * 4, w * 4, mask.data(), w, &mWire
    );
    std::printf("  [Anti-No-Op Thin Wire] didNotErase=%d ncc=%.3f mad=%.3f p90=%.3f std=%.3f\n",
                mWire.didNotErase, mWire.insideNCC, mWire.insideMAD, mWire.insideP90Diff, mWire.origInsideStd);
    check(okM3 == 1 && mWire.didNotErase == 0, "Anti-No-Op Detector accepts thin wire erasure via p90 metric");
}

} // namespace

int main() {
    std::printf("=== NativeAIEditCompositor C++20 Regression Suite ===\n");
    testInvalidArgsAndSmartCrop();
    testGeometricDriftAlignmentAndColorMatch();
    testOverflowBlockingAndHallucinationGates();
    testHarmonicPrefillAndNoOpDetector();

    if (gFailures > 0) {
        std::fprintf(stderr, "FAILED: %d regression(s)\n", gFailures);
        return 1;
    }
    std::printf("ALL NativeAIEditCompositor REGRESSIONS PASSED!\n");
    return 0;
}
