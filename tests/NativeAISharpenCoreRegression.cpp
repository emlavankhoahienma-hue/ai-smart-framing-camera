//
//  NativeAISharpenCoreRegression.cpp
//  AISmartFramingCamera Native C++20 Regression Suite
//
//  Verifies Tier-1 AI detail fusion, hallucination gating, zero chroma drift,
//  Tier-2 directional & defocus Richardson-Lucy restoration, skin protection,
//  tile-boundary continuity (>1024px), and 60 FPS monochrome reveal invariants.
//

#include "../AISmartFramingCamera/Services/NativeAISharpenCore.h"

#include <algorithm>
#include <chrono>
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

std::vector<uint8_t> makeColoredEdgePattern(int32_t w, int32_t h) {
    std::vector<uint8_t> buf(static_cast<std::size_t>(w) * static_cast<std::size_t>(h) * 4u);
    for (int32_t y = 0; y < h; ++y) {
        for (int32_t x = 0; x < w; ++x) {
            const bool checker = (((x / 16) + (y / 16)) & 1) == 0;
            const bool fineBar = ((x % 12) < 6) && (y > h / 4 && y < (3 * h) / 4);
            const float luma = checker ? (fineBar ? 0.80f : 0.68f) : (fineBar ? 0.34f : 0.24f);
            // Warm tinted color (non-gray) to verify chrominance stability
            const uint8_t r = static_cast<uint8_t>(std::clamp(luma * 255.0f * 1.08f, 0.0f, 255.0f));
            const uint8_t g = static_cast<uint8_t>(std::clamp(luma * 255.0f * 0.96f, 0.0f, 255.0f));
            const uint8_t b = static_cast<uint8_t>(std::clamp(luma * 255.0f * 0.82f, 0.0f, 255.0f));
            const std::size_t idx = (static_cast<std::size_t>(y) * static_cast<std::size_t>(w) + static_cast<std::size_t>(x)) * 4u;
            buf[idx + 0] = b;
            buf[idx + 1] = g;
            buf[idx + 2] = r;
            buf[idx + 3] = 255;
        }
    }
    return buf;
}

std::vector<uint8_t> boxBlurBGRA(const std::vector<uint8_t>& src, int32_t w, int32_t h, int32_t radX, int32_t radY) {
    std::vector<uint8_t> dst(src.size(), 255);
    for (int32_t y = 0; y < h; ++y) {
        for (int32_t x = 0; x < w; ++x) {
            int32_t sb = 0, sg = 0, sr = 0, cnt = 0;
            for (int32_t dy = -radY; dy <= radY; ++dy) {
                const int32_t sy = std::clamp(y + dy, 0, h - 1);
                for (int32_t dx = -radX; dx <= radX; ++dx) {
                    const int32_t sx = std::clamp(x + dx, 0, w - 1);
                    const std::size_t idx = (static_cast<std::size_t>(sy) * static_cast<std::size_t>(w) + static_cast<std::size_t>(sx)) * 4u;
                    sb += src[idx + 0];
                    sg += src[idx + 1];
                    sr += src[idx + 2];
                    ++cnt;
                }
            }
            const std::size_t outIdx = (static_cast<std::size_t>(y) * static_cast<std::size_t>(w) + static_cast<std::size_t>(x)) * 4u;
            dst[outIdx + 0] = static_cast<uint8_t>(sb / cnt);
            dst[outIdx + 1] = static_cast<uint8_t>(sg / cnt);
            dst[outIdx + 2] = static_cast<uint8_t>(sr / cnt);
            dst[outIdx + 3] = 255;
        }
    }
    return dst;
}

std::vector<uint8_t> downsample2x(const std::vector<uint8_t>& src, int32_t w, int32_t h) {
    const int32_t dw = w / 2;
    const int32_t dh = h / 2;
    std::vector<uint8_t> dst(static_cast<std::size_t>(dw) * static_cast<std::size_t>(dh) * 4u);
    for (int32_t y = 0; y < dh; ++y) {
        for (int32_t x = 0; x < dw; ++x) {
            int32_t acc[3] = { 0, 0, 0 };
            for (int32_t dy = 0; dy < 2; ++dy) {
                for (int32_t dx = 0; dx < 2; ++dx) {
                    const std::size_t sIdx = (static_cast<std::size_t>(y * 2 + dy) * static_cast<std::size_t>(w) + static_cast<std::size_t>(x * 2 + dx)) * 4u;
                    acc[0] += src[sIdx + 0];
                    acc[1] += src[sIdx + 1];
                    acc[2] += src[sIdx + 2];
                }
            }
            const std::size_t dIdx = (static_cast<std::size_t>(y) * static_cast<std::size_t>(dw) + static_cast<std::size_t>(x)) * 4u;
            dst[dIdx + 0] = static_cast<uint8_t>(acc[0] / 4);
            dst[dIdx + 1] = static_cast<uint8_t>(acc[1] / 4);
            dst[dIdx + 2] = static_cast<uint8_t>(acc[2] / 4);
            dst[dIdx + 3] = 255;
        }
    }
    return dst;
}

double meanAbsDiffInBox(
    const std::vector<uint8_t>& a,
    const std::vector<uint8_t>& b,
    int32_t w,
    int32_t x0, int32_t y0, int32_t x1, int32_t y1
) {
    double sum = 0.0;
    int64_t cnt = 0;
    for (int32_t y = y0; y < y1; ++y) {
        for (int32_t x = x0; x < x1; ++x) {
            const std::size_t idx = (static_cast<std::size_t>(y) * static_cast<std::size_t>(w) + static_cast<std::size_t>(x)) * 4u;
            sum += std::abs(static_cast<int>(a[idx + 1]) - static_cast<int>(b[idx + 1]));
            ++cnt;
        }
    }
    return cnt > 0 ? sum / static_cast<double>(cnt) : 0.0;
}

void testInvalidArguments() {
    uint8_t dummy[64] = {};
    check(nas_fuse_ai_detail_bgra(nullptr, 16, 16, 64, dummy, 16, 16, 64, nullptr, dummy, 64, nullptr) == 0,
          "fuse rejects null input");
    check(nas_optical_restore_bgra(dummy, 4, 4, 16, nullptr, dummy, 16, nullptr) == 0,
          "restore rejects sub-minimum dimensions (<8px)");
    check(nas_reveal_create(dummy, dummy, 16, 16, 32, 0.5f, 0.5f) == nullptr,
          "reveal rejects stride < width*4");
    nas_reveal_destroy(nullptr);
    check(true, "reveal_destroy(nullptr) is safe");
}

void testTier1FusionAndHallucinationGate() {
    constexpr int32_t w = 256;
    constexpr int32_t h = 256;
    const auto sharpFull = makeColoredEdgePattern(w, h);
    const auto softOrig = boxBlurBGRA(sharpFull, w, h, 2, 2);

    // Simulate a 1K-scaled AI image that is sharper BUT has an artificial blue/cool color tint shift
    auto aiHalf = downsample2x(sharpFull, w, h);
    for (std::size_t i = 0; i < aiHalf.size(); i += 4) {
        aiHalf[i + 0] = static_cast<uint8_t>(std::min<int>(255, aiHalf[i + 0] + 35)); // blue shift
        aiHalf[i + 2] = static_cast<uint8_t>(std::max<int>(0, aiHalf[i + 2] - 25));   // red drop
    }

    std::vector<uint8_t> fused(softOrig.size());
    NASFusionParams params{};
    params.detailStrength = 0.95f;
    params.hallucinationGateMinNCC = 0.36f;
    params.hallucinationGateFullNCC = 0.68f;
    params.maxLumaDelta = 0.18f;
    params.maxHaloOvershoot = 0.06f;
    params.noiseFloor = 0.012f;
    params.skinBoxCount = 0;

    NASMetrics metrics{};
    const int32_t ok = nas_fuse_ai_detail_bgra(
        softOrig.data(), w, h, w * 4,
        aiHalf.data(), w / 2, h / 2, (w / 2) * 4,
        &params,
        fused.data(), w * 4,
        &metrics
    );
    check(ok == 1, "Tier-1 fusion succeeds");
    std::printf("  [Tier-1 Fusion] gain=%.2fx coherence=%.3f chromaDrift=%.4f elapsed=%.2fms\n",
                metrics.sharpnessGainRatio, metrics.meanCoherence, metrics.meanChromaDrift, metrics.elapsedMs);
    check(metrics.sharpnessGainRatio > 1.12f, "Tier-1 fusion measurably improves sharpness (>1.12x)");
    check(metrics.meanCoherence > 0.65f, "Tier-1 fusion preserves high NCC coherence on real edges");
    check(metrics.meanChromaDrift < 0.010f, "Tier-1 fusion rejects AI color cast & preserves original chrominance");

    // In-place safety check
    std::vector<uint8_t> inPlace = softOrig;
    const int32_t okInPlace = nas_fuse_ai_detail_bgra(
        inPlace.data(), w, h, w * 4,
        aiHalf.data(), w / 2, h / 2, (w / 2) * 4,
        &params,
        inPlace.data(), w * 4,
        nullptr
    );
    check(okInPlace == 1 && std::memcmp(inPlace.data(), fused.data(), fused.size()) == 0,
          "Tier-1 fusion in-place output matches separate-buffer output bit-for-bit");

    // Hallucination gate test: flat mid-gray original vs AI inventing strong fake stripes
    std::vector<uint8_t> flatOrig(static_cast<std::size_t>(w) * static_cast<std::size_t>(h) * 4u, 128);
    for (std::size_t i = 3; i < flatOrig.size(); i += 4) flatOrig[i] = 255;

    std::vector<uint8_t> fakeAI(static_cast<std::size_t>(w / 2) * static_cast<std::size_t>(h / 2) * 4u, 255);
    for (int32_t y = 0; y < h / 2; ++y) {
        for (int32_t x = 0; x < w / 2; ++x) {
            const uint8_t v = ((x + y) & 2) ? 220 : 40;
            const std::size_t idx = (static_cast<std::size_t>(y) * static_cast<std::size_t>(w / 2) + static_cast<std::size_t>(x)) * 4u;
            fakeAI[idx + 0] = v;
            fakeAI[idx + 1] = v;
            fakeAI[idx + 2] = v;
            fakeAI[idx + 3] = 255;
        }
    }

    std::vector<uint8_t> gatedOut(flatOrig.size());
    NASMetrics gateMetrics{};
    const int32_t okGate = nas_fuse_ai_detail_bgra(
        flatOrig.data(), w, h, w * 4,
        fakeAI.data(), w / 2, h / 2, (w / 2) * 4,
        &params,
        gatedOut.data(), w * 4,
        &gateMetrics
    );
    const double hallDiff = meanAbsDiffInBox(flatOrig, gatedOut, w, 16, 16, w - 16, h - 16);
    std::printf("  [Hallucination Gate] rejectedFrac=%.3f meanAbsDiff=%.3f/255\n",
                gateMetrics.rejectedHallucinationFrac, hallDiff);
    check(okGate == 1 && gateMetrics.rejectedHallucinationFrac > 0.85f && hallDiff < 1.5,
          "Tier-1 hallucination gate completely blocks invented AI texture on flat surfaces");
}

void testTier2OpticalRestoreAndTileContinuity() {
    constexpr int32_t w = 256;
    constexpr int32_t h = 256;
    const auto sharp = makeColoredEdgePattern(w, h);

    // 1. Defocus blur recovery
    const auto defocused = boxBlurBGRA(sharp, w, h, 2, 2);
    std::vector<uint8_t> restoredDefocus(defocused.size());
    NASRestoreParams defParams{};
    defParams.blurType = NASBlurTypeDefocus;
    defParams.blurSeverity = 0.75f;
    defParams.defocusRadiusPx = 1.6f;
    defParams.noiseLevel = 0.15f;
    defParams.detailGain = 0.68f;
    defParams.microContrast = 0.25f;

    NASMetrics defMetrics{};
    const int32_t okDef = nas_optical_restore_bgra(
        defocused.data(), w, h, w * 4,
        &defParams,
        restoredDefocus.data(), w * 4,
        &defMetrics
    );
    std::printf("  [Tier-2 Defocus] gain=%.2fx chromaDrift=%.4f elapsed=%.2fms\n",
                defMetrics.sharpnessGainRatio, defMetrics.meanChromaDrift, defMetrics.elapsedMs);
    check(okDef == 1 && defMetrics.sharpnessGainRatio > 1.18f && defMetrics.meanChromaDrift < 0.008f,
          "Tier-2 defocus restoration increases sharpness (>1.18x) with zero color drift");

    // 2. Horizontal motion blur recovery
    const auto motionBlurred = boxBlurBGRA(sharp, w, h, 3, 0);
    std::vector<uint8_t> restoredMotion(motionBlurred.size());
    NASRestoreParams motParams{};
    motParams.blurType = NASBlurTypeMotion;
    motParams.blurSeverity = 0.82f;
    motParams.motionAngleDeg = 0.0f;
    motParams.motionLengthPx = 5.5f;
    motParams.noiseLevel = 0.15f;
    motParams.detailGain = 0.65f;
    motParams.microContrast = 0.20f;

    NASMetrics motMetrics{};
    const int32_t okMot = nas_optical_restore_bgra(
        motionBlurred.data(), w, h, w * 4,
        &motParams,
        restoredMotion.data(), w * 4,
        &motMetrics
    );
    std::printf("  [Tier-2 Motion] gain=%.2fx chromaDrift=%.4f elapsed=%.2fms\n",
                motMetrics.sharpnessGainRatio, motMetrics.meanChromaDrift, motMetrics.elapsedMs);
    check(okMot == 1 && motMetrics.sharpnessGainRatio > 1.18f && motMetrics.meanChromaDrift < 0.008f,
          "Tier-2 directional motion deconvolution sharpens motion blur cleanly");

    // 3. Skin protection vs focus box priority
    NASRestoreParams semParams = defParams;
    semParams.hasSkin = 1;
    semParams.skinBoxCount = 1;
    semParams.skinBoxes[0] = NASNormBox{ 0.05f, 0.20f, 0.35f, 0.60f }; // left half
    semParams.focusBoxCount = 1;
    semParams.focusBoxes[0] = NASNormBox{ 0.60f, 0.20f, 0.35f, 0.60f }; // right half

    std::vector<uint8_t> restoredSem(defocused.size());
    const int32_t okSem = nas_optical_restore_bgra(
        defocused.data(), w, h, w * 4,
        &semParams,
        restoredSem.data(), w * 4,
        nullptr
    );
    const double skinDiff = meanAbsDiffInBox(defocused, restoredSem, w, 24, 64, 96, 192);
    const double focusDiff = meanAbsDiffInBox(defocused, restoredSem, w, 160, 64, 232, 192);
    std::printf("  [Semantic Mask] skinMeanDelta=%.2f focusMeanDelta=%.2f\n", skinDiff, focusDiff);
    check(okSem == 1 && focusDiff > skinDiff * 1.4,
          "Tier-2 protects skin regions while enhancing focus subject regions");

    // 4. Multi-tile boundary continuity test (1152x1152 crosses kTileCore = 1024)
    constexpr int32_t tw = 1152;
    constexpr int32_t th = 1152;
    std::vector<uint8_t> smoothGrad(static_cast<std::size_t>(tw) * static_cast<std::size_t>(th) * 4u);
    for (int32_t y = 0; y < th; ++y) {
        for (int32_t x = 0; x < tw; ++x) {
            const float wave = 0.5f + 0.32f * std::sin(static_cast<float>(x) * 0.08f) * std::cos(static_cast<float>(y) * 0.08f);
            const uint8_t v = static_cast<uint8_t>(std::clamp(wave * 255.0f, 0.0f, 255.0f));
            const std::size_t idx = (static_cast<std::size_t>(y) * static_cast<std::size_t>(tw) + static_cast<std::size_t>(x)) * 4u;
            smoothGrad[idx + 0] = v;
            smoothGrad[idx + 1] = v;
            smoothGrad[idx + 2] = v;
            smoothGrad[idx + 3] = 255;
        }
    }
    std::vector<uint8_t> tiledOut(smoothGrad.size());
    NASMetrics tiledMetrics{};
    const int32_t okTile = nas_optical_restore_bgra(
        smoothGrad.data(), tw, th, tw * 4,
        &defParams,
        tiledOut.data(), tw * 4,
        &tiledMetrics
    );
    int32_t maxSeamError = 0;
    for (int32_t y = 32; y < th - 32; ++y) {
        const std::size_t idxL = (static_cast<std::size_t>(y) * static_cast<std::size_t>(tw) + 1023u) * 4u;
        const std::size_t idxR = (static_cast<std::size_t>(y) * static_cast<std::size_t>(tw) + 1024u) * 4u;
        const int32_t srcDiff = std::abs(static_cast<int32_t>(smoothGrad[idxR + 1]) - static_cast<int32_t>(smoothGrad[idxL + 1]));
        const int32_t dstDiff = std::abs(static_cast<int32_t>(tiledOut[idxR + 1]) - static_cast<int32_t>(tiledOut[idxL + 1]));
        maxSeamError = std::max(maxSeamError, std::abs(dstDiff - srcDiff));
    }
    std::printf("  [Tile Continuity 1152x1152] maxSeamDiff=%d/255 elapsed=%.1fms\n", maxSeamError, tiledMetrics.elapsedMs);
    check(okTile == 1 && maxSeamError <= 6, "Tiled processing produces zero visible seam across 1024px boundary");

    // 5. High-resolution (2400x1600, baseStep=2) screen-downsampled sharpness check:
    // Ensures 12MP/48MP iPhone captures look unmistakably sharper AFTER downsampling onto iPhone screen!
    constexpr int32_t hw = 2400;
    constexpr int32_t hh = 1600;
    std::vector<uint8_t> hiSharp(static_cast<std::size_t>(hw) * static_cast<std::size_t>(hh) * 4u);
    for (int32_t y = 0; y < hh; ++y) {
        for (int32_t x = 0; x < hw; ++x) {
            const bool band = (((x / 32) + (y / 32)) & 1) == 0;
            const uint8_t v = band ? 196 : 64;
            const std::size_t idx = (static_cast<std::size_t>(y) * static_cast<std::size_t>(hw) + static_cast<std::size_t>(x)) * 4u;
            hiSharp[idx + 0] = v;
            hiSharp[idx + 1] = v;
            hiSharp[idx + 2] = v;
            hiSharp[idx + 3] = 255;
        }
    }
    const auto hiSoft = boxBlurBGRA(hiSharp, hw, hh, 4, 4);
    std::vector<uint8_t> hiRestored(hiSoft.size());
    NASRestoreParams hiParams = defParams;
    hiParams.blurSeverity = 0.25f; // Even mild Gemini estimate must still sharpen visibly on high-res photos!
    hiParams.defocusRadiusPx = 1.2f;
    hiParams.detailGain = 0.45f;
    NASMetrics hiMetrics{};
    const int32_t okHi = nas_optical_restore_bgra(
        hiSoft.data(), hw, hh, hw * 4,
        &hiParams,
        hiRestored.data(), hw * 4,
        &hiMetrics
    );
    // Downsample both soft & restored 2x to simulate iPhone display scaling and compare edge sharpness
    const auto dispSoft = downsample2x(hiSoft, hw, hh);
    const auto dispRestored = downsample2x(hiRestored, hw, hh);
    double softEdgeSum = 0.0, restEdgeSum = 0.0;
    const int32_t dw = hw / 2;
    const int32_t dh = hh / 2;
    for (int32_t y = 4; y < dh - 4; y += 2) {
        for (int32_t x = 4; x < dw - 4; x += 2) {
            const std::size_t idx = (static_cast<std::size_t>(y) * static_cast<std::size_t>(dw) + static_cast<std::size_t>(x)) * 4u;
            const std::size_t idxR = idx + 4u;
            const std::size_t idxD = idx + static_cast<std::size_t>(dw) * 4u;
            softEdgeSum += std::abs(static_cast<int>(dispSoft[idxR + 1]) - static_cast<int>(dispSoft[idx + 1])) +
                           std::abs(static_cast<int>(dispSoft[idxD + 1]) - static_cast<int>(dispSoft[idx + 1]));
            restEdgeSum += std::abs(static_cast<int>(dispRestored[idxR + 1]) - static_cast<int>(dispRestored[idx + 1])) +
                           std::abs(static_cast<int>(dispRestored[idxD + 1]) - static_cast<int>(dispRestored[idx + 1]));
        }
    }
    const double dispGain = restEdgeSum / std::max(softEdgeSum, 1.0);
    std::printf("  [High-Res 2400x1600 -> Screen] fullGain=%.2fx screenGain=%.2fx elapsed=%.1fms\n",
                hiMetrics.sharpnessGainRatio, dispGain, hiMetrics.elapsedMs);
    check(okHi == 1 && dispGain > 1.22,
          "High-res photo remains visibly sharper (>1.22x) even after downsampling to iPhone screen size");
}

void testMonochromeOpticalReveal() {
    constexpr int32_t w = 720;
    constexpr int32_t h = 960;
    // Neutral monochrome edge pattern to assert ZERO color tint / gradient during reveal
    std::vector<uint8_t> orig(static_cast<std::size_t>(w) * static_cast<std::size_t>(h) * 4u);
    std::vector<uint8_t> sharp(orig.size());
    for (int32_t y = 0; y < h; ++y) {
        for (int32_t x = 0; x < w; ++x) {
            const bool edge = ((x / 24) & 1) == 0;
            const uint8_t vo = edge ? 150 : 95;
            const uint8_t vs = edge ? 190 : 65;
            const std::size_t idx = (static_cast<std::size_t>(y) * static_cast<std::size_t>(w) + static_cast<std::size_t>(x)) * 4u;
            orig[idx + 0] = orig[idx + 1] = orig[idx + 2] = vo;
            orig[idx + 3] = 255;
            sharp[idx + 0] = sharp[idx + 1] = sharp[idx + 2] = vs;
            sharp[idx + 3] = 255;
        }
    }

    NASRevealContext* ctx = nas_reveal_create(orig.data(), sharp.data(), w, h, w * 4, 0.5f, 0.45f);
    check(ctx != nullptr, "nas_reveal_create succeeds on 720x960 proxy");

    std::vector<uint8_t> frame(orig.size());
    check(nas_reveal_render_frame(ctx, 0.0f, frame.data(), w * 4) == 1 &&
          std::memcmp(frame.data(), orig.data(), orig.size()) == 0,
          "Reveal progress=0.0 is bit-for-bit identical to original");

    check(nas_reveal_render_frame(ctx, 1.0f, frame.data(), w * 4) == 1 &&
          std::memcmp(frame.data(), sharp.data(), sharp.size()) == 0,
          "Reveal progress=1.0 is bit-for-bit identical to sharpened");

    // Mid-reveal checks: pure monochrome (|R-G|==0, |G-B|==0) + true optical refraction bend on vertical bars
    check(nas_reveal_render_frame(ctx, 0.38f, frame.data(), w * 4) == 1, "Reveal mid-frame renders");
    int32_t maxChromaTint = 0;
    int32_t maxRefractEdgeDelta = 0;
    for (std::size_t i = 0; i < frame.size(); i += 4) {
        const int32_t b = frame[i + 0];
        const int32_t g = frame[i + 1];
        const int32_t r = frame[i + 2];
        maxChromaTint = std::max(maxChromaTint, std::max(std::abs(r - g), std::abs(g - b)));
        const int32_t hi = std::max(static_cast<int32_t>(orig[i + 1]), static_cast<int32_t>(sharp[i + 1]));
        maxRefractEdgeDelta = std::max(maxRefractEdgeDelta, g - hi);
    }
    std::printf("  [Optical Reveal] maxChromaTint=%d maxRefractEdgeDelta=+%d/255\n", maxChromaTint, maxRefractEdgeDelta);
    check(maxChromaTint == 0, "Reveal wavefront has ZERO RGB color tint or rainbow gradient");
    check(maxRefractEdgeDelta >= 45,
          "Optical Lens Refraction visibly displaces pixels across edges inside active glass band");

    // Verify pure specular glass crest magnitude on a uniform mid-gray patch (isolates hairline from refraction)
    std::vector<uint8_t> flatGray(160u * 160u * 4u, 120);
    for (std::size_t i = 3; i < flatGray.size(); i += 4) flatGray[i] = 255;
    NASRevealContext* flatCtx = nas_reveal_create(flatGray.data(), flatGray.data(), 160, 160, 160 * 4, 0.5f, 0.5f);
    std::vector<uint8_t> flatOut(flatGray.size());
    check(flatCtx != nullptr && nas_reveal_render_frame(flatCtx, 0.40f, flatOut.data(), 160 * 4) == 1,
          "Flat-gray reveal crest probe renders");
    int32_t flatMaxCrest = 0;
    int32_t flatMaxChroma = 0;
    for (std::size_t i = 0; i < flatOut.size(); i += 4) {
        const int32_t b = flatOut[i + 0], g = flatOut[i + 1], r = flatOut[i + 2];
        flatMaxChroma = std::max(flatMaxChroma, std::max(std::abs(r - g), std::abs(g - b)));
        flatMaxCrest = std::max(flatMaxCrest, g - 120);
    }
    nas_reveal_destroy(flatCtx);
    std::printf("  [Optical Reveal Crest on Flat] maxChroma=%d pureGlassCrest=+%d/255\n", flatMaxChroma, flatMaxCrest);
    check(flatMaxChroma == 0 && flatMaxCrest >= 16 && flatMaxCrest <= 48,
          "Reveal monochrome optical glass hairline crest is crisp (16..48/255) and strictly neutral");

    // Verify Optical Lens Refraction Ripple radiates outward from focal core (0.5, 0.45) to far corners
    check(nas_reveal_render_frame(ctx, 0.36f, frame.data(), w * 4) == 1, "Reveal mid-ripple frame renders");
    const int32_t coreX = w / 2;
    const int32_t coreY = static_cast<int32_t>(static_cast<float>(h) * 0.45f);
    const double coreDiffFromSharp = meanAbsDiffInBox(frame, sharp, w, coreX - 36, coreY - 36, coreX + 36, coreY + 36);
    const double cornerDiffFromSharp = meanAbsDiffInBox(frame, sharp, w, w - 96, h - 96, w - 24, h - 24);
    std::printf("  [Reveal Lens Refraction Ripple @ p=0.36] coreErr=%.2f cornerErr=%.2f\n",
                coreDiffFromSharp, cornerDiffFromSharp);
    check(coreDiffFromSharp < cornerDiffFromSharp,
          "Optical Lens Refraction Ripple settles focal core cleanly before outer corners");

    // Benchmark 40 frames (60 FPS budget = 16.6ms; target < 12ms even on single core)
    const auto t0 = std::chrono::steady_clock::now();
    for (int32_t f = 1; f <= 40; ++f) {
        const float p = static_cast<float>(f) / 41.0f;
        nas_reveal_render_frame(ctx, p, frame.data(), w * 4);
    }
    const auto t1 = std::chrono::steady_clock::now();
    const double avgMs = std::chrono::duration<double, std::milli>(t1 - t0).count() / 40.0;
    std::printf("  [Optical Reveal 720x960] avgFrame=%.2fms (budget 16.6ms @ 60fps)\n", avgMs);
    check(avgMs < 12.0, "Reveal compositor runs comfortably within 60 FPS budget");

    nas_reveal_destroy(ctx);

    // 20 create/render/destroy cycles to verify leak-free RAII lifecycle
    for (int32_t c = 0; c < 20; ++c) {
        NASRevealContext* tmp = nas_reveal_create(orig.data(), sharp.data(), 160, 160, 160 * 4, 0.5f, 0.5f);
        std::vector<uint8_t> smallOut(160u * 160u * 4u);
        if (!tmp || nas_reveal_render_frame(tmp, 0.5f, smallOut.data(), 160 * 4) != 1) {
            ++gFailures;
        }
        nas_reveal_destroy(tmp);
    }
    check(true, "20x create/render/destroy lifecycle cycles completed cleanly");
}

void testMonochromeMaskDustDissolve() {
    constexpr int32_t w = 360;
    constexpr int32_t h = 480;
    const std::size_t pxCount = static_cast<std::size_t>(w) * static_cast<std::size_t>(h);
    std::vector<uint8_t> orig(pxCount * 4u);
    std::vector<uint8_t> edited(pxCount * 4u);
    std::vector<uint8_t> mask(pxCount, 0);

    const int32_t cx = w / 2;
    const int32_t cy = h / 2;
    constexpr int32_t rad = 72;

    for (int32_t y = 0; y < h; ++y) {
        for (int32_t x = 0; x < w; ++x) {
            const std::size_t pIdx = static_cast<std::size_t>(y) * static_cast<std::size_t>(w) + static_cast<std::size_t>(x);
            const std::size_t bIdx = pIdx * 4u;
            const int32_t dx = x - cx;
            const int32_t dy = y - cy;
            const bool inside = (dx * dx + dy * dy) <= (rad * rad);
            mask[pIdx] = inside ? 255 : 0;

            const uint8_t vo = inside ? 110 : 88;
            const uint8_t ve = inside ? 176 : 88;
            orig[bIdx + 0] = orig[bIdx + 1] = orig[bIdx + 2] = vo;
            orig[bIdx + 3] = 255;
            edited[bIdx + 0] = edited[bIdx + 1] = edited[bIdx + 2] = ve;
            edited[bIdx + 3] = 255;
        }
    }

    // Invalid arg safety
    check(nas_mask_dust_create(nullptr, mask.data(), w, h, w * 4, w) == nullptr,
          "mask_dust_create rejects null orig");
    nas_mask_dust_destroy(nullptr);

    NASMaskDustContext* ctx = nas_mask_dust_create(orig.data(), mask.data(), w, h, w * 4, w);
    check(ctx != nullptr, "nas_mask_dust_create succeeds on 360x480 masked proxy");

    std::vector<uint8_t> frame(orig.size());
    // Resolve must fail cleanly before set_target is called
    check(nas_mask_dust_render_resolve(ctx, 0.5f, 1.0f, frame.data(), w * 4) == 0,
          "mask_dust_render_resolve rejects call before target image is attached");

    // Waiting frame: strictly bit-exact outside mask, visible pure-monochrome shimmer inside mask
    check(nas_mask_dust_render_waiting(ctx, 0.75f, frame.data(), w * 4) == 1,
          "nas_mask_dust_render_waiting renders cleanly");
    int32_t maxOutsideDiff = 0;
    int32_t maxChromaTint = 0;
    int32_t maxInsideLift = 0;
    for (std::size_t i = 0; i < pxCount; ++i) {
        const std::size_t b = i * 4u;
        const int32_t chB = frame[b + 0];
        const int32_t chG = frame[b + 1];
        const int32_t chR = frame[b + 2];
        maxChromaTint = std::max(maxChromaTint, std::max(std::abs(chR - chG), std::abs(chG - chB)));
        if (mask[i] == 0) {
            maxOutsideDiff = std::max(maxOutsideDiff, std::abs(chG - static_cast<int32_t>(orig[b + 1])));
        } else {
            maxInsideLift = std::max(maxInsideLift, chG - static_cast<int32_t>(orig[b + 1]));
        }
    }
    std::printf("  [Mask Dust Waiting] maxOutsideDiff=%d maxChromaTint=%d maxInsideLift=+%d/255\n",
                maxOutsideDiff, maxChromaTint, maxInsideLift);
    check(maxOutsideDiff == 0, "Waiting dust particles NEVER modify pixels outside mask");
    check(maxChromaTint == 0, "Waiting dust particles are 100% pure monochrome (zero RGB tint)");
    check(maxInsideLift >= 12 && maxInsideLift <= 80,
          "Waiting dust particles produce clearly visible subtle silver shimmer inside mask");

    // Attach target edited image & verify rim-inward dissolve + exact endpoint
    check(nas_mask_dust_set_target(ctx, edited.data(), w * 4) == 1,
          "nas_mask_dust_set_target attaches edited proxy");

    check(nas_mask_dust_render_resolve(ctx, 1.0f, 1.2f, frame.data(), w * 4) == 1 &&
          std::memcmp(frame.data(), edited.data(), edited.size()) == 0,
          "Mask dust resolve progress=1.0 is bit-for-bit identical to edited image");

    check(nas_mask_dust_render_resolve(ctx, 0.36f, 1.2f, frame.data(), w * 4) == 1,
          "Mask dust mid-resolve frame renders cleanly");

    // Verify outside remains bit-exact AND outer rim of circle settles before deep center core
    int32_t midOutsideDiff = 0;
    int32_t midChromaTint = 0;
    for (std::size_t i = 0; i < pxCount; ++i) {
        const std::size_t b = i * 4u;
        const int32_t chB = frame[b + 0];
        const int32_t chG = frame[b + 1];
        const int32_t chR = frame[b + 2];
        midChromaTint = std::max(midChromaTint, std::max(std::abs(chR - chG), std::abs(chG - chB)));
        if (mask[i] == 0) {
            midOutsideDiff = std::max(midOutsideDiff, std::abs(chG - static_cast<int32_t>(orig[b + 1])));
        }
    }
    const double rimErr = meanAbsDiffInBox(frame, edited, w, cx + rad - 14, cy - 8, cx + rad - 2, cy + 8);
    const double coreErr = meanAbsDiffInBox(frame, edited, w, cx - 10, cy - 10, cx + 10, cy + 10);
    std::printf("  [Mask Dust Resolve @ p=0.36] rimErr=%.2f coreErr=%.2f outsideDiff=%d chromaTint=%d\n",
                rimErr, coreErr, midOutsideDiff, midChromaTint);
    check(midOutsideDiff == 0 && midChromaTint == 0,
          "Mask dust resolve stays bit-exact outside mask with zero RGB tint");
    check(rimErr < coreErr,
          "Mask dust dissolve collapses cleanly from outer rim inward to core");

    // Benchmark 40 resolve frames
    const auto t0 = std::chrono::steady_clock::now();
    for (int32_t f = 1; f <= 40; ++f) {
        const float p = static_cast<float>(f) / 41.0f;
        nas_mask_dust_render_resolve(ctx, p, 1.0f + p, frame.data(), w * 4);
    }
    const auto t1 = std::chrono::steady_clock::now();
    const double avgMs = std::chrono::duration<double, std::milli>(t1 - t0).count() / 40.0;
    std::printf("  [Mask Dust Resolve 360x480] avgFrame=%.2fms (budget 16.6ms @ 60fps)\n", avgMs);
    check(avgMs < 8.0, "Mask dust resolve runs well within 60 FPS budget");

    nas_mask_dust_destroy(ctx);

    for (int32_t c = 0; c < 15; ++c) {
        NASMaskDustContext* tmp = nas_mask_dust_create(orig.data(), mask.data(), 120, 120, 120 * 4, 120);
        std::vector<uint8_t> smallOut(120u * 120u * 4u);
        if (!tmp || nas_mask_dust_render_waiting(tmp, 0.5f, smallOut.data(), 120 * 4) != 1) {
            ++gFailures;
        }
        nas_mask_dust_destroy(tmp);
    }
    check(true, "15x mask_dust create/render/destroy cycles completed cleanly");
}

} // namespace

int main() {
    std::printf("=== NativeAISharpenCore C++20 Regression Suite ===\n");
    testInvalidArguments();
    testTier1FusionAndHallucinationGate();
    testTier2OpticalRestoreAndTileContinuity();
    testMonochromeOpticalReveal();
    testMonochromeMaskDustDissolve();

    if (gFailures > 0) {
        std::fprintf(stderr, "FAILED: %d regression(s)\n", gFailures);
        return 1;
    }
    std::printf("ALL NativeAISharpenCore REGRESSIONS PASSED!\n");
    return 0;
}
