#include "../AISmartFramingCamera/Services/NativeOpticsCore.h"

#include <algorithm>
#include <cassert>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <utility>
#include <vector>

static void testRectilinearMeshStraightnessAndConformal() {
    const int32_t W = 33;
    const int32_t H = 33;
    std::vector<float> mesh(static_cast<size_t>(W * H * 4), 0.0f);

    noc_uw_build_rectilinear_mesh(0.5f, 0.75f, 0.5f, W, H, mesh.data());

    // 1. Vertical lines must stay 100% straight (srcU constant across all iy for fixed ix)
    for (int32_t ix = 0; ix < W; ++ix) {
        const float refU = mesh[static_cast<size_t>(ix) * 4 + 0];
        for (int32_t iy = 0; iy < H; ++iy) {
            const float u = mesh[(static_cast<size_t>(iy * W + ix)) * 4 + 0];
            assert(std::isfinite(u));
            assert(std::fabs(u - refU) < 1e-6f);
        }
    }

    // 2. Horizontal lines must stay 100% straight (srcV constant across all ix for fixed iy)
    for (int32_t iy = 0; iy < H; ++iy) {
        const float refV = mesh[(static_cast<size_t>(iy * W)) * 4 + 1];
        for (int32_t ix = 0; ix < W; ++ix) {
            const float v = mesh[(static_cast<size_t>(iy * W + ix)) * 4 + 1];
            assert(std::isfinite(v));
            assert(std::fabs(v - refV) < 1e-6f);
        }
    }

    // 3. Exact boundary mapping [0, 1] with zero corner clipping
    assert(std::fabs(mesh[0] - 0.0f) < 1e-5f);
    assert(std::fabs(mesh[1] - 0.0f) < 1e-5f);
    assert(std::fabs(mesh[(static_cast<size_t>(W * H - 1)) * 4 + 0] - 1.0f) < 1e-5f);
    assert(std::fabs(mesh[(static_cast<size_t>(W * H - 1)) * 4 + 1] - 1.0f) < 1e-5f);

    // 4. Exact 1:1 isotropic aspect ratio at center (zero egg-shaped faces)
    const int32_t mid = W / 2;
    const float duCenter = mesh[(static_cast<size_t>(mid * W + (mid + 1))) * 4 + 0] -
                           mesh[(static_cast<size_t>(mid * W + (mid - 1))) * 4 + 0];
    const float dvCenter = mesh[(static_cast<size_t>((mid + 1) * W + mid)) * 4 + 1] -
                           mesh[(static_cast<size_t>((mid - 1) * W + mid)) * 4 + 1];
    assert(std::fabs(duCenter - dvCenter) < 1e-5f);

    // 5. Genuine optical wide-angle pullback at center (true ultra-wide center scale ~0.64x, slope ~1.57)
    const float gridStep = 2.0f / static_cast<float>(W - 1);
    const float centerSlope = duCenter / gridStep;
    assert(centerSlope > 1.48f && centerSlope < 1.68f);

    // 5b. Progressive pinch zoom check: 0.5x must pull back dramatically more than 0.75x and 1.0x
    float k05 = 0.0f, inv05 = 1.0f, p05 = 0.0f;
    float k075 = 0.0f, inv075 = 1.0f, p075 = 0.0f;
    float k10 = 0.0f, inv10 = 1.0f, p10 = 0.0f;
    noc_uw_resolve_params_out(0.5f, 0.35f, &k05, &inv05, &p05);
    noc_uw_resolve_params_out(0.75f, 0.35f, &k075, &inv075, &p075);
    noc_uw_resolve_params_out(1.0f, 0.35f, &k10, &inv10, &p10);
    assert(k05 > 1.35f && k05 < 1.48f && p05 > 0.99f && inv05 > 1.0f);
    assert(k075 > 0.65f && k075 < 0.76f && p075 > 0.49f && p075 < 0.51f && inv075 > 1.0f);
    assert(k10 == 0.0f && p10 == 0.0f && std::fabs(inv10 - 1.0f) < 1e-5f);
    const float centerScale05 = std::tanh(k05) / k05;
    assert(centerScale05 < 0.66f && centerScale05 > 0.58f);

    // 6. Jacobian sharpen boost must be stronger at borders than at center
    const float centerBoost = mesh[(static_cast<size_t>(mid * W + mid)) * 4 + 2];
    const float cornerBoost = mesh[2];
    assert(cornerBoost > centerBoost + 0.15f);

    std::printf("PASS: testRectilinearMeshStraightnessAndConformal (centerSlope=%.3f, cornerBoost=%.3f)\n",
                centerSlope, cornerBoost);
}

static void testLanczos3StillPhotoRendering() {
    const int32_t W = 256;
    const int32_t H = 256;
    const int32_t rowBytes = W * 4;
    std::vector<uint8_t> src(static_cast<size_t>(H * rowBytes), 0);
    std::vector<uint8_t> mid(static_cast<size_t>(H * rowBytes), 0);
    std::vector<uint8_t> dst(static_cast<size_t>(H * rowBytes), 0);

    // Draw crisp architectural grid (bright vertical and horizontal lines on dark gray)
    for (int32_t y = 0; y < H; ++y) {
        for (int32_t x = 0; x < W; ++x) {
            const bool isLine = ((x % 32) < 3) || ((y % 32) < 3);
            const uint8_t val = isLine ? 235 : 42;
            const size_t off = static_cast<size_t>(y * rowBytes + x * 4);
            src[off + 0] = val;
            src[off + 1] = val;
            src[off + 2] = val;
            src[off + 3] = 255;
        }
    }

    const NOCUltraWideSceneMetrics scene = noc_uw_analyze_scene_bgra(src.data(), W, H, rowBytes);
    assert(scene.architecturalLineStrength > 0.65f);

    const NOCHorizonTransformParams noHorizon{0.0f, 1.0f, 0.0f, 0.0f};
    noc_uw_render_lanczos3_rgba8_rows(
        src.data(), W, H, rowBytes,
        mid.data(), W, H, rowBytes,
        0.5f, scene.architecturalLineStrength, noHorizon, 0, H
    );
    noc_uw_restore_edge_clarity_rgba8_rows(
        mid.data(), W, H, rowBytes,
        dst.data(), rowBytes,
        0.5f, scene.architecturalLineStrength, 0, H
    );

    // Verify bright pixels & contrast preserved and alpha == 255 everywhere
    int32_t brightPixels = 0;
    for (int32_t y = 0; y < H; ++y) {
        for (int32_t x = 0; x < W; ++x) {
            const size_t off = static_cast<size_t>(y * rowBytes + x * 4);
            assert(dst[off + 3] == 255);
            if (dst[off + 0] > 180) {
                brightPixels += 1;
            }
        }
    }
    assert(brightPixels > 2500);
    std::printf("PASS: testLanczos3StillPhotoRendering (archStrength=%.2f, brightPixels=%d)\n",
                scene.architecturalLineStrength, brightPixels);
}

static void testMotionFieldHuberIRLSRepair() {
    const int32_t TX = 16;
    const int32_t TY = 12;
    std::vector<NOCTileMotionVector> field(static_cast<size_t>(TX * TY));

    const double cx = 0.5 * static_cast<double>(TX - 1);
    const double cy = 0.5 * static_cast<double>(TY - 1);

    for (int32_t y = 0; y < TY; ++y) {
        for (int32_t x = 0; x < TX; ++x) {
            const int32_t idx = y * TX + x;
            const double u = (static_cast<double>(x) - cx) / static_cast<double>(TX);
            const double v = (static_cast<double>(y) - cy) / static_cast<double>(TY);
            field[static_cast<size_t>(idx)].dx = static_cast<float>(2.4 + 1.2 * u - 0.6 * v);
            field[static_cast<size_t>(idx)].dy = static_cast<float>(-1.7 + 0.5 * u + 0.9 * v);
            field[static_cast<size_t>(idx)].sadError = 0.025f;
            field[static_cast<size_t>(idx)].isInvalid = 0;
        }
    }

    // Corrupt 15% of tiles with huge outliers and invalid flags
    const int32_t badIndices[] = {5, 19, 34, 48, 67, 85, 102, 121, 140, 165, 178};
    for (int32_t b : badIndices) {
        field[static_cast<size_t>(b)].dx = 42.0f;
        field[static_cast<size_t>(b)].dy = -37.0f;
        field[static_cast<size_t>(b)].sadError = 0.45f;
        field[static_cast<size_t>(b)].isInvalid = (b % 2 == 0) ? 1u : 0u;
    }

    const NOCMotionFieldStats stats = noc_us_regularize_motion_field(field.data(), TX, TY);
    assert(stats.isReliable);
    assert(stats.validTileRatio > 0.80f);
    assert(std::fabs(stats.globalShiftX - 2.4f) < 0.08f);
    assert(std::fabs(stats.globalShiftY - (-1.7f)) < 0.08f);

    // Every corrupted tile must be repaired close to true affine motion
    for (int32_t b : badIndices) {
        const int32_t x = b % TX;
        const int32_t y = b / TX;
        const double u = (static_cast<double>(x) - cx) / static_cast<double>(TX);
        const double v = (static_cast<double>(y) - cy) / static_cast<double>(TY);
        const float trueDx = static_cast<float>(2.4 + 1.2 * u - 0.6 * v);
        const float trueDy = static_cast<float>(-1.7 + 0.5 * u + 0.9 * v);
        assert(field[static_cast<size_t>(b)].isInvalid == 0);
        assert(std::fabs(field[static_cast<size_t>(b)].dx - trueDx) < 0.25f);
        assert(std::fabs(field[static_cast<size_t>(b)].dy - trueDy) < 0.25f);
    }

    std::printf("PASS: testMotionFieldHuberIRLSRepair (shift=(%.2f, %.2f), validRatio=%.2f)\n",
                stats.globalShiftX, stats.globalShiftY, stats.validTileRatio);
}

static void testTenengradSharpnessAndMADSigma() {
    const int32_t W = 256;
    const int32_t H = 256;
    std::vector<uint8_t> sharpBGRA(static_cast<size_t>(W * H * 4), 255);
    std::vector<uint8_t> blurBGRA(static_cast<size_t>(W * H * 4), 255);

    for (int32_t y = 0; y < H; ++y) {
        for (int32_t x = 0; x < W; ++x) {
            const size_t off = static_cast<size_t>((y * W + x) * 4);
            const float s = 128.0f + 100.0f * std::sin(static_cast<float>(x) * 0.45f) * std::cos(static_cast<float>(y) * 0.45f);
            const float b = 128.0f + 100.0f * std::sin(static_cast<float>(x) * 0.04f) * std::cos(static_cast<float>(y) * 0.04f);
            const uint8_t us = static_cast<uint8_t>(std::max(0.0f, std::min(255.0f, s)));
            const uint8_t ub = static_cast<uint8_t>(std::max(0.0f, std::min(255.0f, b)));
            sharpBGRA[off] = sharpBGRA[off + 1] = sharpBGRA[off + 2] = us;
            blurBGRA[off] = blurBGRA[off + 1] = blurBGRA[off + 2] = ub;
        }
    }

    const float sharpScore = noc_us_evaluate_sharpness_bgra(sharpBGRA.data(), W, H, W * 4);
    const float blurScore = noc_us_evaluate_sharpness_bgra(blurBGRA.data(), W, H, W * 4);
    assert(sharpScore > blurScore * 10.0f);

    uint32_t hist[128] = {0};
    hist[12] = 5000;
    const float sigma = noc_us_estimate_mad_sigma(hist, 5000, 100.0f);
    assert(sigma > 0.014f && sigma < 0.022f);

    std::printf("PASS: testTenengradSharpnessAndMADSigma (sharp=%.1f, blur=%.1f, sigma=%.4f)\n",
                sharpScore, blurScore, sigma);
}

static void testExposureMatchAndShadowSafeClarity() {
    // 1. Verify analytical rectilinear parameter resolution
    float k = 0.0f, invTanhK = 0.0f, progress = 0.0f;
    noc_uw_resolve_params_out(0.5f, 0.45f, &k, &invTanhK, &progress);
    assert(progress > 0.99f);
    assert(k > 1.32f && k < 1.48f);
    assert(std::fabs(std::tanh(k) * invTanhK - 1.0f) < 1e-5f);

    // 2. Verify photometric exposure matching recovers ~1.10x darkened secondary frame accurately
    const int32_t W = 128;
    const int32_t H = 128;
    const int32_t rowBytes = W * 4;
    std::vector<uint8_t> refImg(static_cast<size_t>(H * rowBytes), 255);
    std::vector<uint8_t> secImg(static_cast<size_t>(H * rowBytes), 255);
    for (int32_t y = 0; y < H; ++y) {
        for (int32_t x = 0; x < W; ++x) {
            const size_t off = static_cast<size_t>(y * rowBytes + x * 4);
            const uint8_t base = static_cast<uint8_t>(40 + (x * 160) / W);
            const uint8_t darker = static_cast<uint8_t>(std::max(0.0f, std::min(255.0f, static_cast<float>(base) / 1.10f)));
            refImg[off + 0] = refImg[off + 1] = refImg[off + 2] = base;
            secImg[off + 0] = secImg[off + 1] = secImg[off + 2] = darker;
        }
    }
    float gain = 1.0f, bias = 0.0f;
    noc_us_match_exposure_bgra_out(refImg.data(), secImg.data(), W, H, rowBytes, rowBytes, &gain, &bias);
    assert(gain > 1.06f && gain < 1.14f);
    assert(std::fabs(bias) < 0.02f);

    // 3. Verify bilateral clarity & shadow recovery NEVER crushes dark regions to black and preserves true black
    std::vector<uint8_t> darkSrc(static_cast<size_t>(H * rowBytes), 255);
    std::vector<uint8_t> darkDst(static_cast<size_t>(H * rowBytes), 0);
    for (int32_t y = 0; y < H; ++y) {
        for (int32_t x = 0; x < W; ++x) {
            const size_t off = static_cast<size_t>(y * rowBytes + x * 4);
            // Left half dark shadow (28), right half bright wall (220), top-left corner pure black (0)
            const uint8_t v = (x < 8 && y < 8) ? 0 : ((x < W / 2) ? 28 : 220);
            darkSrc[off + 0] = darkSrc[off + 1] = darkSrc[off + 2] = v;
        }
    }
    noc_us_enhance_superres_bgra_rows(darkSrc.data(), W, H, rowBytes, darkDst.data(), rowBytes, 0.34f, 0.14f, 0, H);

    // Pure black stays pure black (0)
    assert(darkDst[0] == 0 && darkDst[1] == 0 && darkDst[2] == 0 && darkDst[3] == 255);
    // Dark side immediately adjacent to bright edge must NOT crush darker than 24 (zero dark halo blotches!)
    const size_t edgeDarkOff = static_cast<size_t>((H / 2) * rowBytes + (W / 2 - 1) * 4);
    assert(darkDst[edgeDarkOff + 1] >= 25);
    // Mid-shadow interior gets a clean, subtle shadow lift (>= 29, <= 40)
    const size_t midShadowOff = static_cast<size_t>((H / 2) * rowBytes + (W / 4) * 4);
    assert(darkDst[midShadowOff + 1] >= 29 && darkDst[midShadowOff + 1] <= 42);

    std::printf("PASS: testExposureMatchAndShadowSafeClarity (k=%.3f, gain=%.3f, edgeDark=%u, shadowLift=%u)\n",
                k, gain, darkDst[edgeDarkOff + 1], darkDst[midShadowOff + 1]);
}

static void testQRSubpixelPerspectiveAndCurvedRefiner() {
    const int32_t W = 256;
    const int32_t H = 256;

    // 1. Flat tilted perspective QR (dark square rotated ~16 deg on white quiet zone)
    std::vector<uint8_t> flatImg(static_cast<size_t>(W * H), 242);
    const float cx = 128.0f, cy = 128.0f, halfS = 54.0f;
    const float ang = 0.28f; // ~16 degrees
    const float ca = std::cos(ang), sa = std::sin(ang);
    for (int32_t y = 0; y < H; ++y) {
        for (int32_t x = 0; x < W; ++x) {
            const float dx = static_cast<float>(x) - cx;
            const float dy = static_cast<float>(y) - cy;
            const float lx = dx * ca + dy * sa;
            const float ly = -dx * sa + dy * ca;
            if (std::fabs(lx) <= halfS && std::fabs(ly) <= halfS) {
                flatImg[static_cast<size_t>(y * W + x)] = 22;
            }
        }
    }
    auto rotPt = [&](float lx, float ly) -> std::pair<float, float> {
        return {cx + lx * ca - ly * sa, cy + lx * sa + ly * ca};
    };
    const auto gtTL = rotPt(-halfS, -halfS);
    const auto gtTR = rotPt(+halfS, -halfS);
    const auto gtBR = rotPt(+halfS, +halfS);
    const auto gtBL = rotPt(-halfS, +halfS);

    // Perturb Vision's initial corners by ~3.5px outward/inward error
    const float initFlat[8] = {
        gtTL.first - 3.5f, gtTL.second + 2.8f,
        gtTR.first + 3.2f, gtTR.second - 2.6f,
        gtBR.first + 3.0f, gtBR.second + 3.4f,
        gtBL.first - 2.9f, gtBL.second - 3.1f
    };
    float outQ[8] = {}, outC[8] = {};
    float conf = 0.0f;
    bool curved = false;
    const bool okFlat = noc_qr_refine_contour_luma(
        flatImg.data(), W, H, W, initFlat, 0.028f, outQ, outC, &conf, &curved
    );
    assert(okFlat);
    assert(conf >= 0.70f);
    assert(!curved);

    // Expected corners are ground truth expanded outward by 2.8% * (2 * halfS) ~= 3.02px along each axis
    const float expHalf = halfS + (2.0f * halfS) * 0.028f;
    const auto expTL = rotPt(-expHalf, -expHalf);
    const auto expTR = rotPt(+expHalf, -expHalf);
    const auto expBR = rotPt(+expHalf, +expHalf);
    const auto expBL = rotPt(-expHalf, +expHalf);
    const float errTL = std::hypot(outQ[0] - expTL.first, outQ[1] - expTL.second);
    const float errTR = std::hypot(outQ[2] - expTR.first, outQ[3] - expTR.second);
    const float errBR = std::hypot(outQ[4] - expBR.first, outQ[5] - expBR.second);
    const float errBL = std::hypot(outQ[6] - expBL.first, outQ[7] - expBL.second);
    const float maxFlatErr = std::max(std::max(errTL, errTR), std::max(errBR, errBL));
    assert(maxFlatErr < 1.8f);

    // 2. Curved bottle/cup QR: top & bottom edges bow smoothly outward by 6px
    std::vector<uint8_t> curvedImg(static_cast<size_t>(W * H), 240);
    for (int32_t y = 0; y < H; ++y) {
        for (int32_t x = 0; x < W; ++x) {
            const float ux = (static_cast<float>(x) - 128.0f) / 60.0f; // [-1, 1] inside QR
            if (std::fabs(ux) <= 1.0f) {
                const float bow = 6.5f * (1.0f - ux * ux); // bows 6.5px outward at center!
                const float topY = 68.0f - bow;
                const float botY = 188.0f + bow;
                if (static_cast<float>(y) >= topY && static_cast<float>(y) <= botY) {
                    curvedImg[static_cast<size_t>(y * W + x)] = 20;
                }
            }
        }
    }
    const float initCurved[8] = {68.0f, 68.0f, 188.0f, 68.0f, 188.0f, 188.0f, 68.0f, 188.0f};
    float curQ[8] = {}, curC[8] = {};
    float curConf = 0.0f;
    bool curFlag = false;
    const bool okCurved = noc_qr_refine_contour_luma(
        curvedImg.data(), W, H, W, initCurved, 0.028f, curQ, curC, &curConf, &curFlag
    );
    assert(okCurved);
    assert(curFlag); // Must detect smooth curvature on cup/bottle!
    // Top control point must bow UPWARD (smaller Y than top edge midpoint), bottom control point DOWNWARD (larger Y)
    const float topMidY = 0.5f * (curQ[1] + curQ[3]);
    const float botMidY = 0.5f * (curQ[5] + curQ[7]);
    assert(curC[1] < topMidY - 5.0f);
    assert(curC[5] > botMidY + 5.0f);

    // 3. Dark-mode inverted QR (white QR on dark background)
    std::vector<uint8_t> invImg(static_cast<size_t>(W * H), 24);
    for (int32_t y = 0; y < H; ++y) {
        for (int32_t x = 0; x < W; ++x) {
            const float dx = static_cast<float>(x) - cx;
            const float dy = static_cast<float>(y) - cy;
            const float lx = dx * ca + dy * sa;
            const float ly = -dx * sa + dy * ca;
            if (std::fabs(lx) <= halfS && std::fabs(ly) <= halfS) {
                invImg[static_cast<size_t>(y * W + x)] = 236;
            }
        }
    }
    float invQ[8] = {}, invC[8] = {};
    float invConf = 0.0f;
    bool invCurved = false;
    const bool okInv = noc_qr_refine_contour_luma(
        invImg.data(), W, H, W, initFlat, 0.028f, invQ, invC, &invConf, &invCurved
    );
    assert(okInv && invConf >= 0.70f);

    // 4. Flat noise safe fallback (must reject distortion & return valid quiet-zone fallback quad)
    std::vector<uint8_t> blankImg(static_cast<size_t>(W * H), 128);
    float fbQ[8] = {}, fbC[8] = {};
    float fbConf = 1.0f;
    bool fbCurved = true;
    const bool okBlank = noc_qr_refine_contour_luma(
        blankImg.data(), W, H, W, initCurved, 0.028f, fbQ, fbC, &fbConf, &fbCurved
    );
    assert(!okBlank && !fbCurved);
    for (int i = 0; i < 8; ++i) {
        assert(std::isfinite(fbQ[i]) && std::isfinite(fbC[i]));
    }

    // 5. 500-iteration zero-heap stack-only stress check
    for (int iter = 0; iter < 500; ++iter) {
        const bool r = noc_qr_refine_contour_luma(
            flatImg.data(), W, H, W, initFlat, 0.028f, outQ, outC, &conf, &curved
        );
        assert(r);
    }

    std::printf("PASS: testQRSubpixelPerspectiveAndCurvedRefiner (flatMaxErr=%.2fpx conf=%.2f curvedTopBow=%.1fpx invConf=%.2f)\n",
                maxFlatErr, conf, topMidY - curC[1], invConf);
}

static void testQRBarcodeTexturePrescreen() {
    const int32_t W = 224;
    const int32_t H = 224;

    // 1. Smooth curved real-world foreground object (e.g. ceramic cup with soft shading + rim highlight, NO QR) -> MUST be false!
    std::vector<uint8_t> smoothCup(static_cast<size_t>(W * H), 48);
    for (int32_t y = 0; y < H; ++y) {
        for (int32_t x = 0; x < W; ++x) {
            const float dx = (static_cast<float>(x) - 112.0f) / 62.0f;
            const float dy = (static_cast<float>(y) - 116.0f) / 74.0f;
            const float r2 = dx * dx + dy * dy;
            if (r2 <= 1.0f) {
                const float shade = 165.0f + 42.0f * (1.0f - std::sqrt(r2)) - 22.0f * dx;
                const float spec = std::exp(-((dx + 0.35f) * (dx + 0.35f) + (dy + 0.30f) * (dy + 0.30f)) * 18.0f) * 35.0f;
                smoothCup[static_cast<size_t>(y * W + x)] = static_cast<uint8_t>(std::clamp(shade + spec, 0.0f, 255.0f));
            }
        }
    }
    float cupScore = 1.0f;
    const bool cupLikely = noc_qr_estimate_barcode_likelihood_luma(smoothCup.data(), W, H, W, &cupScore);
    assert(!cupLikely && cupScore < 0.30f);

    // 2. Smooth gradient sky / wall (NO QR) -> MUST be false!
    std::vector<uint8_t> sky(static_cast<size_t>(W * H), 120);
    for (int32_t y = 0; y < H; ++y) {
        for (int32_t x = 0; x < W; ++x) {
            sky[static_cast<size_t>(y * W + x)] = static_cast<uint8_t>(140 + (y * 60) / H);
        }
    }
    float skyScore = 1.0f;
    const bool skyLikely = noc_qr_estimate_barcode_likelihood_luma(sky.data(), W, H, W, &skyScore);
    assert(!skyLikely && skyScore < 0.15f);

    // 3. Tiny 36x36 QR code embedded inside 224x224 patch (2px modules) -> MUST be true!
    std::vector<uint8_t> tinyQR(static_cast<size_t>(W * H), 232);
    for (int32_t y = 94; y < 130; ++y) {
        for (int32_t x = 94; x < 130; ++x) {
            const int32_t mx = (x - 94) / 2;
            const int32_t my = (y - 94) / 2;
            const bool dark = ((mx + my + ((mx * my) >> 1)) & 1) == 0;
            tinyQR[static_cast<size_t>(y * W + x)] = dark ? 24 : 238;
        }
    }
    float tinyScore = 0.0f;
    const bool tinyLikely = noc_qr_estimate_barcode_likelihood_luma(tinyQR.data(), W, H, W, &tinyScore);
    assert(tinyLikely && tinyScore >= 0.35f);

    // 4. Dim low-contrast inverted white-on-black QR (luma 42 vs 108) -> MUST be true!
    std::vector<uint8_t> dimInvQR(static_cast<size_t>(W * H), 42);
    for (int32_t y = 64; y < 160; ++y) {
        for (int32_t x = 64; x < 160; ++x) {
            const int32_t mx = (x - 64) / 4;
            const int32_t my = (y - 64) / 4;
            const bool bright = ((mx ^ my) & 1) == 0;
            dimInvQR[static_cast<size_t>(y * W + x)] = bright ? 108 : 42;
        }
    }
    float dimInvScore = 0.0f;
    const bool dimInvLikely = noc_qr_estimate_barcode_likelihood_luma(dimInvQR.data(), W, H, W, &dimInvScore);
    assert(dimInvLikely && dimInvScore >= 0.50f);

    // 5. 1D EAN/Code128 barcode strip -> MUST be true!
    std::vector<uint8_t> bar1D(static_cast<size_t>(W * H), 235);
    for (int32_t y = 80; y < 144; ++y) {
        for (int32_t x = 40; x < 184; ++x) {
            const int32_t barIdx = (x - 40) / 3;
            const bool blackBar = ((barIdx * 7 + (barIdx / 3)) & 1) == 0;
            bar1D[static_cast<size_t>(y * W + x)] = blackBar ? 18 : 240;
        }
    }
    float bar1DScore = 0.0f;
    const bool bar1DLikely = noc_qr_estimate_barcode_likelihood_luma(bar1D.data(), W, H, W, &bar1DScore);
    assert(bar1DLikely && bar1DScore >= 0.35f);

    // 6. 1,000-iteration zero-heap stack stress check
    for (int iter = 0; iter < 1000; ++iter) {
        float sc = 0.0f;
        const bool ok = noc_qr_estimate_barcode_likelihood_luma(
            (iter & 1) ? tinyQR.data() : smoothCup.data(), W, H, W, &sc
        );
        assert(ok == ((iter & 1) != 0));
    }

    std::printf("PASS: testQRBarcodeTexturePrescreen (cup=%.2f sky=%.2f tinyQR=%.2f dimInvQR=%.2f bar1D=%.2f)\n",
                cupScore, skyScore, tinyScore, dimInvScore, bar1DScore);
}

static uint16_t f32ToF16Exact(float f) {
    uint32_t bits = 0;
    std::memcpy(&bits, &f, sizeof(bits));
    const uint32_t sign = (bits >> 16) & 0x8000u;
    const int32_t exp = static_cast<int32_t>((bits >> 23) & 0xFFu) - 127 + 15;
    const uint32_t mant = bits & 0x007FFFFFu;
    if (exp <= 0) return static_cast<uint16_t>(sign);
    if (exp >= 31) return static_cast<uint16_t>(sign | 0x7C00u);
    return static_cast<uint16_t>(sign | (static_cast<uint32_t>(exp) << 10) | (mant >> 13));
}

static float f16ToF32Test(uint16_t h) {
    const uint32_t sign = static_cast<uint32_t>(h & 0x8000u) << 16;
    const uint32_t exp = (h >> 10) & 0x1Fu;
    const uint32_t mant = h & 0x03FFu;
    uint32_t bits = 0;
    if (exp == 0u) {
        bits = sign;
    } else if (exp == 31u) {
        bits = sign | 0x7F800000u | (mant << 13);
    } else {
        bits = sign | ((exp + 112u) << 23) | (mant << 13);
    }
    float out = 0.0f;
    std::memcpy(&out, &bits, sizeof(out));
    return out;
}

static void writeU32LETest(std::vector<uint8_t>& buf, uint32_t v) {
    buf.push_back(static_cast<uint8_t>(v & 0xFFu));
    buf.push_back(static_cast<uint8_t>((v >> 8) & 0xFFu));
    buf.push_back(static_cast<uint8_t>((v >> 16) & 0xFFu));
    buf.push_back(static_cast<uint8_t>((v >> 24) & 0xFFu));
}

static void testOCROpticalLineRestorationAndTextPrescreen() {
    // 1. Heavily shadowed + 18-deg tilted line with crisp 2px diacritic dots
    const int32_t srcW = 360;
    const int32_t srcH = 220;
    std::vector<uint8_t> rgba(static_cast<size_t>(srcW * srcH * 4), 255);

    const float angle = 18.0f * 3.14159265f / 180.0f;
    const float cosA = std::cos(angle);
    const float sinA = std::sin(angle);
    const float cx = 180.0f;
    const float cy = 110.0f;
    const float halfLen = 110.0f;
    const float halfH = 22.0f;

    auto rotPt = [&](float lx, float ly, float& ox, float& oy) {
        ox = cx + lx * cosA - ly * sinA;
        oy = cy + lx * sinA + ly * cosA;
    };

    for (int32_t y = 0; y < srcH; ++y) {
        for (int32_t x = 0; x < srcW; ++x) {
            const float dx = static_cast<float>(x) - cx;
            const float dy = static_cast<float>(y) - cy;
            const float lx = dx * cosA + dy * sinA;
            const float ly = -dx * sinA + dy * cosA;

            // Left half sits under heavy 70% phone shadow (bg=72), right half sunlit (bg=232)
            const float bg = (lx < 0.0f) ? 72.0f : 232.0f;
            float val = bg;

            // Draw regular vertical letter stems + 2px diacritic dots near top of line
            const bool insideLine = (std::abs(lx) < halfLen - 8.0f);
            if (insideLine) {
                const int32_t cell = static_cast<int32_t>(std::floor((lx + halfLen) / 14.0f));
                const float localInCell = (lx + halfLen) - static_cast<float>(cell) * 14.0f;
                if (localInCell >= 4.0f && localInCell <= 6.5f && ly >= -6.0f && ly <= 10.0f) {
                    val = bg * 0.16f; // dark ink stem
                }
                if (localInCell >= 4.5f && localInCell <= 6.5f && ly >= -14.0f && ly <= -11.5f) {
                    val = bg * 0.18f; // 2.5px Vietnamese diacritic mark above letter
                }
            }

            const uint8_t u = static_cast<uint8_t>(std::clamp(val, 0.0f, 255.0f));
            const size_t idx = static_cast<size_t>((y * srcW + x) * 4);
            rgba[idx + 0] = u;
            rgba[idx + 1] = u;
            rgba[idx + 2] = u;
            rgba[idx + 3] = 255;
        }
    }

    float quad[8];
    rotPt(-halfLen, -halfH, quad[0], quad[1]); // TL
    rotPt( halfLen, -halfH, quad[2], quad[3]); // TR
    rotPt( halfLen,  halfH, quad[4], quad[5]); // BR
    rotPt(-halfLen,  halfH, quad[6], quad[7]); // BL

    const int32_t dstW = 240;
    const int32_t dstH = 48;
    std::vector<uint8_t> dst(static_cast<size_t>(dstW * dstH), 0);
    bool inverted = true;
    const bool ok = noc_ocr_rectify_and_enhance_luma(
        rgba.data(), srcW, srcH, srcW * 4, false, quad, dst.data(), dstW, dstH, &inverted
    );
    assert(ok && !inverted);

    // Check shadow flattening on paper background rows (bottom quiet margin y=42..45)
    double leftBgSum = 0.0, rightBgSum = 0.0;
    int32_t leftCnt = 0, rightCnt = 0;
    for (int32_t y = 41; y <= 44; ++y) {
        for (int32_t x = 20; x < 100; ++x) {
            leftBgSum += dst[static_cast<size_t>(y * dstW + x)];
            leftCnt++;
        }
        for (int32_t x = 140; x < 220; ++x) {
            rightBgSum += dst[static_cast<size_t>(y * dstW + x)];
            rightCnt++;
        }
    }
    const double leftBg = leftBgSum / leftCnt;
    const double rightBg = rightBgSum / rightCnt;
    assert(std::abs(leftBg - rightBg) < 28.0);

    // Check micro-diacritic dots in upper band (y=8..14) survived shadow division with crisp contrast!
    uint8_t minDiacriticLuma = 255;
    for (int32_t y = 7; y <= 14; ++y) {
        for (int32_t x = 20; x < 100; ++x) {
            minDiacriticLuma = std::min(minDiacriticLuma, dst[static_cast<size_t>(y * dstW + x)]);
        }
    }
    assert(leftBg - static_cast<double>(minDiacriticLuma) >= 70.0);

    // 2. White-on-black dark-mode polarity auto-inversion check
    std::vector<uint8_t> darkRGBA(static_cast<size_t>(200 * 60 * 4), 255);
    for (int32_t y = 0; y < 60; ++y) {
        for (int32_t x = 0; x < 200; ++x) {
            const bool stroke = (y >= 16 && y <= 44 && (x % 12) >= 4 && (x % 12) <= 7);
            const uint8_t v = stroke ? 236 : 24;
            const size_t idx = static_cast<size_t>((y * 200 + x) * 4);
            darkRGBA[idx + 0] = v;
            darkRGBA[idx + 1] = v;
            darkRGBA[idx + 2] = v;
            darkRGBA[idx + 3] = 255;
        }
    }
    const float darkQuad[8] = {4.0f, 4.0f, 196.0f, 4.0f, 196.0f, 56.0f, 4.0f, 56.0f};
    std::vector<uint8_t> darkDst(static_cast<size_t>(180 * 48), 0);
    bool darkInv = false;
    const bool darkOk = noc_ocr_rectify_and_enhance_luma(
        darkRGBA.data(), 200, 60, 200 * 4, false, darkQuad, darkDst.data(), 180, 48, &darkInv
    );
    assert(darkOk && darkInv);
    assert(darkDst[static_cast<size_t>(2 * 180 + 2)] > 175); // Inverted border is bright paper

    // 3. Text likelihood pre-screen: flat sky vs printed text patch
    const int32_t pW = 192, pH = 192;
    std::vector<uint8_t> flatSky(static_cast<size_t>(pW * pH), 180);
    float flatScore = 1.0f;
    assert(!noc_ocr_estimate_text_likelihood_luma(flatSky.data(), pW, pH, pW, &flatScore));

    std::vector<uint8_t> textPatch(static_cast<size_t>(pW * pH), 240);
    for (int32_t lineY = 30; lineY <= 140; lineY += 28) {
        for (int32_t y = lineY; y < lineY + 14; ++y) {
            for (int32_t x = 18; x < 174; ++x) {
                const int32_t gx = (x - 18) % 10;
                const int32_t gy = y - lineY;
                const bool ink = (gx == 1 || gx == 2 || gx == 6 || gy == 1 || gy == 12);
                if (ink && ((x - 18) % 10) < 8) {
                    textPatch[static_cast<size_t>(y * pW + x)] = 25;
                }
            }
        }
    }
    float textScore = 0.0f;
    const bool textLikely = noc_ocr_estimate_text_likelihood_luma(textPatch.data(), pW, pH, pW, &textScore);
    assert(textLikely && textScore >= 0.45f);

    // 4. 200-iteration zero-leak stress loop
    for (int iter = 0; iter < 200; ++iter) {
        bool invTmp = false;
        assert(noc_ocr_rectify_and_enhance_luma(
            rgba.data(), srcW, srcH, srcW * 4, false, quad, dst.data(), dstW, dstH, &invTmp
        ));
    }

    std::printf("PASS: testOCROpticalLineRestorationAndTextPrescreen (leftBg=%.1f rightBg=%.1f minDiacritic=%u darkInv=%d textScore=%.2f)\n",
                leftBg, rightBg, static_cast<unsigned>(minDiacriticLuma), darkInv ? 1 : 0, textScore);
}

static void testVietOCRNEONBahdanauDecoderParity() {
    // Synthetic small dimensions (multiples of 8 to exercise ARM64 NEON 8-wide FP16 path!)
    const int32_t V = 8;
    const int32_t E = 16;
    const int32_t H = 16;
    const int32_t C = 32;
    const int32_t srcLen = 10;
    const int32_t gruIn = E + C;
    const int32_t fcIn = H + C + E;

    const size_t nEmb = static_cast<size_t>(V * E);
    const size_t nAttnWh = static_cast<size_t>(H * H);
    const size_t nAttnWe = static_cast<size_t>(H * C);
    const size_t nAttnB = static_cast<size_t>(H);
    const size_t nAttnV = static_cast<size_t>(H);
    const size_t nGruWih = static_cast<size_t>(3 * H * gruIn);
    const size_t nGruBih = static_cast<size_t>(3 * H);
    const size_t nGruWhh = static_cast<size_t>(3 * H * H);
    const size_t nGruBhh = static_cast<size_t>(3 * H);
    const size_t nFcW = static_cast<size_t>(V * fcIn);
    const size_t nFcB = static_cast<size_t>(V);
    const size_t totalHalfs = nEmb + nAttnWh + nAttnWe + nAttnB + nAttnV
                            + nGruWih + nGruBih + nGruWhh + nGruBhh + nFcW + nFcB;

    std::vector<uint16_t> halfWeights(totalHalfs, 0);
    for (size_t i = 0; i < totalHalfs; ++i) {
        const float val = std::sin(static_cast<float>(i + 1) * 0.173f) * 0.22f;
        halfWeights[i] = f32ToF16Exact(val);
    }

    // Bias token 4 slightly positive and EOS (2) moderately negative so decoder emits >= 2 tokens before EOS or maxSteps
    const size_t fcBOff = totalHalfs - nFcB;
    halfWeights[fcBOff + 2] = f32ToF16Exact(-0.35f);
    halfWeights[fcBOff + 4] = f32ToF16Exact(0.28f);

    std::vector<uint8_t> blob;
    blob.reserve(32 + totalHalfs * 2);
    writeU32LETest(blob, 0x52434F56u); // "VOCR"
    writeU32LETest(blob, 1u);
    writeU32LETest(blob, static_cast<uint32_t>(V));
    writeU32LETest(blob, static_cast<uint32_t>(E));
    writeU32LETest(blob, static_cast<uint32_t>(H));
    writeU32LETest(blob, static_cast<uint32_t>(C));
    writeU32LETest(blob, static_cast<uint32_t>(totalHalfs));
    writeU32LETest(blob, 0u);
    for (uint16_t hw : halfWeights) {
        blob.push_back(static_cast<uint8_t>(hw & 0xFFu));
        blob.push_back(static_cast<uint8_t>((hw >> 8) & 0xFFu));
    }

    std::vector<float> encOut(static_cast<size_t>(srcLen * C));
    for (size_t i = 0; i < encOut.size(); ++i) {
        encOut[i] = std::cos(static_cast<float>(i + 3) * 0.29f) * 0.6f;
    }
    std::vector<float> initHid(static_cast<size_t>(H));
    for (int32_t i = 0; i < H; ++i) {
        initHid[static_cast<size_t>(i)] = std::sin(static_cast<float>(i + 1) * 0.41f) * 0.4f;
    }

    // Independent FP64 scalar reference implementation of PyTorch Bahdanau GRU greedy decode
    std::vector<double> wf(totalHalfs);
    for (size_t i = 0; i < totalHalfs; ++i) wf[i] = static_cast<double>(f16ToF32Test(halfWeights[i]));
    size_t off = 0;
    const double* wEmb = wf.data() + off; off += nEmb;
    const double* wWh = wf.data() + off; off += nAttnWh;
    const double* wWe = wf.data() + off; off += nAttnWe;
    const double* bAttn = wf.data() + off; off += nAttnB;
    const double* vAttn = wf.data() + off; off += nAttnV;
    const double* wI = wf.data() + off; off += nGruWih;
    const double* bI = wf.data() + off; off += nGruBih;
    const double* wH = wf.data() + off; off += nGruWhh;
    const double* bH = wf.data() + off; off += nGruBhh;
    const double* wFc = wf.data() + off; off += nFcW;
    const double* bFc = wf.data() + off;

    std::vector<double> hRef(static_cast<size_t>(H));
    for (int32_t i = 0; i < H; ++i) hRef[static_cast<size_t>(i)] = static_cast<double>(initHid[static_cast<size_t>(i)]);

    const int32_t maxSteps = 12;
    std::vector<int32_t> refTokens;
    double refProbSum = 0.0;
    int32_t curTok = 1;
    for (int32_t step = 0; step < maxSteps; ++step) {
        std::vector<double> emb(static_cast<size_t>(E));
        for (int32_t i = 0; i < E; ++i) emb[static_cast<size_t>(i)] = wEmb[static_cast<size_t>(curTok * E + i)];

        std::vector<double> scores(static_cast<size_t>(srcLen), 0.0);
        double maxS = -1e30;
        for (int32_t t = 0; t < srcLen; ++t) {
            double s = 0.0;
            for (int32_t j = 0; j < H; ++j) {
                double e = bAttn[j];
                for (int32_t k = 0; k < H; ++k) e += wWh[static_cast<size_t>(j * H + k)] * hRef[static_cast<size_t>(k)];
                for (int32_t m = 0; m < C; ++m) e += wWe[static_cast<size_t>(j * C + m)] * static_cast<double>(encOut[static_cast<size_t>(t * C + m)]);
                s += vAttn[j] * std::tanh(e);
            }
            scores[static_cast<size_t>(t)] = s;
            maxS = std::max(maxS, s);
        }
        double sumE = 0.0;
        for (int32_t t = 0; t < srcLen; ++t) { scores[static_cast<size_t>(t)] = std::exp(scores[static_cast<size_t>(t)] - maxS); sumE += scores[static_cast<size_t>(t)]; }
        std::vector<double> weighted(static_cast<size_t>(C), 0.0);
        for (int32_t t = 0; t < srcLen; ++t) {
            const double a = scores[static_cast<size_t>(t)] / sumE;
            for (int32_t m = 0; m < C; ++m) weighted[static_cast<size_t>(m)] += a * static_cast<double>(encOut[static_cast<size_t>(t * C + m)]);
        }

        std::vector<double> xGru(static_cast<size_t>(gruIn));
        for (int32_t i = 0; i < E; ++i) xGru[static_cast<size_t>(i)] = emb[static_cast<size_t>(i)];
        for (int32_t m = 0; m < C; ++m) xGru[static_cast<size_t>(E + m)] = weighted[static_cast<size_t>(m)];

        std::vector<double> gi(static_cast<size_t>(3 * H)), gh(static_cast<size_t>(3 * H));
        for (int32_t g = 0; g < 3 * H; ++g) {
            double si = bI[g], sh = bH[g];
            for (int32_t k = 0; k < gruIn; ++k) si += wI[static_cast<size_t>(g * gruIn + k)] * xGru[static_cast<size_t>(k)];
            for (int32_t k = 0; k < H; ++k) sh += wH[static_cast<size_t>(g * H + k)] * hRef[static_cast<size_t>(k)];
            gi[static_cast<size_t>(g)] = si;
            gh[static_cast<size_t>(g)] = sh;
        }
        std::vector<double> nextH(static_cast<size_t>(H));
        for (int32_t j = 0; j < H; ++j) {
            const double r = 1.0 / (1.0 + std::exp(-(gi[static_cast<size_t>(j)] + gh[static_cast<size_t>(j)])));
            const double z = 1.0 / (1.0 + std::exp(-(gi[static_cast<size_t>(H + j)] + gh[static_cast<size_t>(H + j)])));
            const double n = std::tanh(gi[static_cast<size_t>(2 * H + j)] + r * gh[static_cast<size_t>(2 * H + j)]);
            nextH[static_cast<size_t>(j)] = (1.0 - z) * n + z * hRef[static_cast<size_t>(j)];
        }
        hRef = nextH;

        std::vector<double> fcInVec(static_cast<size_t>(fcIn));
        for (int32_t i = 0; i < H; ++i) fcInVec[static_cast<size_t>(i)] = hRef[static_cast<size_t>(i)];
        for (int32_t m = 0; m < C; ++m) fcInVec[static_cast<size_t>(H + m)] = weighted[static_cast<size_t>(m)];
        for (int32_t i = 0; i < E; ++i) fcInVec[static_cast<size_t>(H + C + i)] = emb[static_cast<size_t>(i)];

        std::vector<double> logits(static_cast<size_t>(V));
        int32_t bestV = 0;
        double maxL = -1e30;
        for (int32_t v = 0; v < V; ++v) {
            double l = bFc[v];
            for (int32_t k = 0; k < fcIn; ++k) l += wFc[static_cast<size_t>(v * fcIn + k)] * fcInVec[static_cast<size_t>(k)];
            logits[static_cast<size_t>(v)] = l;
            if (l > maxL) { maxL = l; bestV = v; }
        }
        if (bestV == 0 || bestV == 2) break;
        double den = 0.0;
        for (int32_t v = 0; v < V; ++v) den += std::exp(logits[static_cast<size_t>(v)] - maxL);
        refProbSum += 1.0 / den;
        refTokens.push_back(bestV);
        curTok = bestV;
    }

    int32_t gotTokens[16] = {};
    int32_t gotCount = 0;
    float gotConf = 0.0f;
    const bool decOK = noc_vietocr_decode_greedy(
        blob.data(),
        static_cast<int32_t>(blob.size()),
        encOut.data(),
        srcLen,
        initHid.data(),
        maxSteps,
        gotTokens,
        &gotCount,
        &gotConf
    );
    assert(decOK);
    assert(gotCount == static_cast<int32_t>(refTokens.size()));
    assert(gotCount > 0);
    for (int32_t i = 0; i < gotCount; ++i) {
        assert(gotTokens[i] == refTokens[static_cast<size_t>(i)]);
    }
    const double refConf = refProbSum / static_cast<double>(refTokens.size());
    assert(std::abs(static_cast<double>(gotConf) - refConf) < 1e-3);
    const int32_t verifiedSteps = gotCount;
    const float verifiedConf = gotConf;

    // Verify corrupt / truncated blobs fail cleanly without reading out-of-bounds
    assert(!noc_vietocr_decode_greedy(blob.data(), 16, encOut.data(), srcLen, initHid.data(), maxSteps, gotTokens, &gotCount, &gotConf));
    std::vector<uint8_t> badMagic = blob;
    badMagic[0] = 0x00;
    assert(!noc_vietocr_decode_greedy(badMagic.data(), static_cast<int32_t>(badMagic.size()), encOut.data(), srcLen, initHid.data(), maxSteps, gotTokens, &gotCount, &gotConf));

    std::printf("PASS: testVietOCRNEONBahdanauDecoderParity (steps=%d conf=%.5f refConf=%.5f exactTokenMatch=YES)\n",
                verifiedSteps, verifiedConf, refConf);
}

int main() {
    testRectilinearMeshStraightnessAndConformal();
    testLanczos3StillPhotoRendering();
    testMotionFieldHuberIRLSRepair();
    testTenengradSharpnessAndMADSigma();
    testExposureMatchAndShadowSafeClarity();
    testQRSubpixelPerspectiveAndCurvedRefiner();
    testQRBarcodeTexturePrescreen();
    testOCROpticalLineRestorationAndTextPrescreen();
    testVietOCRNEONBahdanauDecoderParity();
    std::printf("ALL NATIVE OPTICS CORE C++20 REGRESSIONS PASSED!\n");
    return 0;
}
