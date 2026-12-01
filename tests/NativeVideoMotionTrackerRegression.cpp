#include "../AISmartFramingCamera/Services/NativeVideoMotionTracker.h"

#include <algorithm>
#include <cassert>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <vector>

namespace {

static void mapUprightToRawForTest(
    int32_t orientationCode,
    float u,
    float v,
    float& rawU,
    float& rawV
) {
    switch (orientationCode) {
        case 2: rawU = 1.0f - u; rawV = v; break;
        case 3: rawU = 1.0f - u; rawV = 1.0f - v; break;
        case 4: rawU = u;        rawV = 1.0f - v; break;
        case 5: rawU = v;        rawV = u; break;
        case 6: rawU = v;        rawV = 1.0f - u; break;
        case 7: rawU = 1.0f - v; rawV = 1.0f - u; break;
        case 8: rawU = 1.0f - v; rawV = u; break;
        default: rawU = u;       rawV = v; break;
    }
}

static void testDownsampleAll8EXIFOrientations() {
    const int32_t rawW = 128;
    const int32_t rawH = 96;
    const int32_t dstW = 64;
    const int32_t dstH = 48;

    for (int32_t orient = 1; orient <= 8; ++orient) {
        std::vector<uint8_t> yPlane(static_cast<size_t>(rawW * rawH), 20);

        // Paint a bright square strictly at upright normalized (u in [0.10, 0.25], v in [0.10, 0.25])
        for (int32_t ry = 0; ry < rawH; ++ry) {
            for (int32_t rx = 0; rx < rawW; ++rx) {
                // Find if this raw pixel lies near mapped upright target (0.175, 0.175)
                float targetRawU = 0.0f, targetRawV = 0.0f;
                mapUprightToRawForTest(orient, 0.175f, 0.175f, targetRawU, targetRawV);
                const float ru = (static_cast<float>(rx) + 0.5f) / static_cast<float>(rawW);
                const float rv = (static_cast<float>(ry) + 0.5f) / static_cast<float>(rawH);
                if (std::fabs(ru - targetRawU) <= 0.08f && std::fabs(rv - targetRawV) <= 0.08f) {
                    yPlane[static_cast<size_t>(ry * rawW + rx)] = 240;
                }
            }
        }

        std::vector<uint8_t> dst(static_cast<size_t>(dstW * dstH), 0);
        nvmt_downsample_nv12_luma_upright(
            yPlane.data(),
            rawW,
            rawH,
            rawW,
            orient,
            dst.data(),
            dstW,
            dstH
        );

        // Peak centroid in upright dst MUST land near (0.175 * dstW, 0.175 * dstH)
        double sumW = 0.0, sumX = 0.0, sumY = 0.0;
        for (int32_t dy = 0; dy < dstH; ++dy) {
            for (int32_t dx = 0; dx < dstW; ++dx) {
                const uint8_t val = dst[static_cast<size_t>(dy * dstW + dx)];
                if (val > 150) {
                    sumW += static_cast<double>(val);
                    sumX += static_cast<double>(dx) * static_cast<double>(val);
                    sumY += static_cast<double>(dy) * static_cast<double>(val);
                }
            }
        }
        assert(sumW > 0.0);
        const double normX = (sumX / sumW) / static_cast<double>(dstW);
        const double normY = (sumY / sumW) / static_cast<double>(dstH);
        assert(std::fabs(normX - 0.175) < 0.05);
        assert(std::fabs(normY - 0.175) < 0.05);
    }
    std::printf("[PASS] testDownsampleAll8EXIFOrientations (EXIF 1..8)\n");
}

static void testNV12DescriptorAndCosineDistance() {
    const int32_t W = 128;
    const int32_t H = 128;
    std::vector<uint8_t> yA(static_cast<size_t>(W * H), 120);
    std::vector<uint8_t> cA(static_cast<size_t>((W / 2) * (H / 2) * 2), 128);
    std::vector<uint8_t> yB(static_cast<size_t>(W * H), 120);
    std::vector<uint8_t> cB(static_cast<size_t>((W / 2) * (H / 2) * 2), 128);

    // Subject A: bright warm top (high Cr), dark cool bottom (high Cb) + vertical stripes
    // Subject B: dark cool top (high Cb), bright warm bottom (high Cr) + horizontal stripes
    for (int32_t y = 0; y < H; ++y) {
        const bool isTop = y < H / 2;
        for (int32_t x = 0; x < W; ++x) {
            const uint8_t stripeV = ((x / 4) % 2 == 0) ? 210 : 150;
            const uint8_t stripeH = ((y / 4) % 2 == 0) ? 210 : 150;
            yA[static_cast<size_t>(y * W + x)] = isTop ? stripeV : 55;
            yB[static_cast<size_t>(y * W + x)] = isTop ? 55 : stripeH;
        }
    }
    for (int32_t cy = 0; cy < H / 2; ++cy) {
        const bool isTop = cy < H / 4;
        for (int32_t cx = 0; cx < W / 2; ++cx) {
            const size_t idx = static_cast<size_t>((cy * (W / 2) + cx) * 2);
            cA[idx + 0] = isTop ? 80 : 195;
            cA[idx + 1] = isTop ? 205 : 85;
            cB[idx + 0] = isTop ? 195 : 80;
            cB[idx + 1] = isTop ? 85 : 205;
        }
    }

    float descA[NVMT_DESC_DIM] = {};
    float descB[NVMT_DESC_DIM] = {};
    const bool okA = nvmt_extract_nv12_descriptor(
        yA.data(), W, cA.data(), W, W, H, 1, 0.10f, 0.10f, 0.90f, 0.90f, descA
    );
    const bool okB = nvmt_extract_nv12_descriptor(
        yB.data(), W, cB.data(), W, W, H, 1, 0.10f, 0.10f, 0.90f, 0.90f, descB
    );
    assert(okA && okB);

    float normA = 0.0f, normB = 0.0f;
    for (int i = 0; i < NVMT_DESC_DIM; ++i) {
        assert(std::isfinite(descA[i]) && std::isfinite(descB[i]));
        normA += descA[i] * descA[i];
        normB += descB[i] * descB[i];
    }
    assert(std::fabs(std::sqrt(normA) - 1.0f) < 1e-4f);
    assert(std::fabs(std::sqrt(normB) - 1.0f) < 1e-4f);

    const float selfDist = nvmt_descriptor_cosine_distance(descA, descA);
    const float crossDist = nvmt_descriptor_cosine_distance(descA, descB);
    assert(selfDist < 1e-5f);
    assert(crossDist > 0.35f);

    std::printf("[PASS] testNV12DescriptorAndCosineDistance (self=%.6f, cross=%.4f)\n", selfDist, crossDist);
}

static uint8_t synthTexturePixel(float x, float y) {
    // Rich multi-frequency texture with strong corners in both X and Y for pyramidal IC-LK
    const float v = 128.0f
        + 42.0f * std::sin(x * 0.23f) * std::cos(y * 0.19f)
        + 36.0f * std::cos(x * 0.41f + y * 0.31f)
        + 28.0f * std::sin(x * 0.67f - y * 0.53f)
        + 18.0f * std::sin(x * 0.11f + 0.5f) * std::sin(y * 0.13f);
    return static_cast<uint8_t>(std::clamp(v, 0.0f, 255.0f));
}

static void testPyramidalGMCWithOutlierRejection() {
    const int32_t W = 160;
    const int32_t H = 120;
    const float trueShiftX = 5.5f;
    const float trueShiftY = -3.5f;

    std::vector<uint8_t> prev(static_cast<size_t>(W * H), 0);
    std::vector<uint8_t> curr(static_cast<size_t>(W * H), 0);

    for (int32_t y = 0; y < H; ++y) {
        for (int32_t x = 0; x < W; ++x) {
            prev[static_cast<size_t>(y * W + x)] = synthTexturePixel(static_cast<float>(x), static_cast<float>(y));
            // Background shifts by (+trueShiftX, +trueShiftY): curr(x, y) = prev(x - dx, y - dy)
            float sx = static_cast<float>(x) - trueShiftX;
            float sy = static_cast<float>(y) - trueShiftY;
            // Inject a moving foreground distractor block in the center moving in the OPPOSITE direction
            if (x >= 60 && x < 100 && y >= 40 && y < 80) {
                sx = static_cast<float>(x) + 9.0f;
                sy = static_cast<float>(y) + 7.0f;
            }
            curr[static_cast<size_t>(y * W + x)] = synthTexturePixel(sx, sy);
        }
    }

    float estDx = 0.0f, estDy = 0.0f, inlierRatio = 0.0f;
    nvmt_estimate_global_motion_luma(prev.data(), curr.data(), W, H, &estDx, &estDy, &inlierRatio);

    const float expectedDx = trueShiftX / static_cast<float>(W);
    const float expectedDy = trueShiftY / static_cast<float>(H);
    const float errX = std::fabs(estDx - expectedDx);
    const float errY = std::fabs(estDy - expectedDy);
    assert(inlierRatio >= 0.45f);
    assert(errX < 0.008f);
    assert(errY < 0.008f);

    std::printf(
        "[PASS] testPyramidalGMCWithOutlierRejection (est=(%.4f, %.4f), exp=(%.4f, %.4f), inliers=%.2f)\n",
        estDx, estDy, expectedDx, expectedDy, inlierRatio
    );
}

static void makeUnitDescriptor(int seedMode, float* out108) {
    float normSq = 0.0f;
    for (int i = 0; i < NVMT_DESC_DIM; ++i) {
        float val = 0.0f;
        if (seedMode == 0) {
            val = (i % 3 == 0) ? 1.0f : 0.1f;
        } else if (seedMode == 1) {
            val = (i % 3 == 1) ? 1.0f : 0.1f;
        } else {
            val = (i % 3 == 2) ? 1.0f : 0.1f;
        }
        out108[i] = val;
        normSq += val * val;
    }
    const float inv = 1.0f / std::sqrt(normSq);
    for (int i = 0; i < NVMT_DESC_DIM; ++i) {
        out108[i] *= inv;
    }
}

static void testBidirectionalAssociationOcclusionAndMultiAnchor() {
    // 1. Curved dancer + camera shake + 12-frame occlusion with passing different-color distractor
    {
        const int32_t N = 80;
        std::vector<double> ts(static_cast<size_t>(N));
        std::vector<float> gmcDx(static_cast<size_t>(N), 0.0f);
        std::vector<float> gmcDy(static_cast<size_t>(N), 0.0f);
        std::vector<int32_t> offsets;
        std::vector<NVMTDetection> dets;
        std::vector<float> descs;
        offsets.push_back(0);

        float descTarget[NVMT_DESC_DIM], descDistractor[NVMT_DESC_DIM];
        makeUnitDescriptor(0, descTarget);
        makeUnitDescriptor(1, descDistractor);

        auto truePosX = [](int32_t f) -> float {
            return 0.20f + 0.55f * (static_cast<float>(f) / 79.0f) + 0.03f * std::sin(static_cast<float>(f) * 0.2f);
        };
        auto truePosY = [](int32_t f) -> float {
            return 0.52f + 0.06f * std::cos(static_cast<float>(f) * 0.15f);
        };

        for (int32_t f = 0; f < N; ++f) {
            ts[static_cast<size_t>(f)] = static_cast<double>(f) / 15.0;
            gmcDx[static_cast<size_t>(f)] = (f > 0) ? (0.008f * std::sin(static_cast<float>(f) * 0.7f)) : 0.0f;

            const bool occluded = (f >= 30 && f <= 41);
            if (!occluded) {
                NVMTDetection d{};
                d.cx = truePosX(f);
                d.cy = truePosY(f);
                d.w = 0.14f;
                d.h = 0.34f;
                d.headY = d.cy - d.h * 0.48f;
                d.confidence = 0.90f;
                d.categoryId = 1;
                dets.push_back(d);
                descs.insert(descs.end(), descTarget, descTarget + NVMT_DESC_DIM);
            }

            // Passing distractor crossing right over the occluded region with opposite velocity & different descriptor
            NVMTDetection dist{};
            dist.cx = 0.80f - 0.60f * (static_cast<float>(f) / 79.0f);
            dist.cy = 0.52f;
            dist.w = 0.15f;
            dist.h = 0.35f;
            dist.headY = dist.cy - dist.h * 0.48f;
            dist.confidence = 0.88f;
            dist.categoryId = 1;
            dets.push_back(dist);
            descs.insert(descs.end(), descDistractor, descDistractor + NVMT_DESC_DIM);

            offsets.push_back(static_cast<int32_t>(dets.size()));
        }

        // Anchor chosen in the first third (frame 15, det 0)
        NVMTAnchor anc{};
        anc.frameIdx = 15;
        anc.detIdx = 0;
        anc.cx = truePosX(15);
        anc.cy = truePosY(15);
        anc.w = 0.14f;
        anc.h = 0.34f;
        anc.headY = anc.cy - 0.16f;
        anc.categoryId = 1;

        std::vector<NVMTTrackSample> track(static_cast<size_t>(N));
        NVMTTrackDiagnostics diag{};
        const bool ok = nvmt_associate_bidirectional(
            N, ts.data(), gmcDx.data(), gmcDy.data(),
            offsets.data(), dets.data(), descs.data(),
            1, &anc, descTarget,
            track.data(), &diag
        );
        assert(ok);
        assert(diag.occludedCount >= 10);
        assert(diag.lockedCount >= 60);

        // Verify re-acquisition after occlusion stayed on the true dancer (NOT the distractor!)
        for (int32_t f = 45; f < N; ++f) {
            const float err = std::fabs(track[static_cast<size_t>(f)].cx - truePosX(f));
            assert(err < 0.025f);
        }
        // Verify smooth bridge during occlusion frames 30..41
        for (int32_t f = 30; f <= 41; ++f) {
            const float err = std::fabs(track[static_cast<size_t>(f)].cx - truePosX(f));
            assert(err < 0.055f);
        }
    }

    // 2. Identical-uniform K-pop pair + Multi-Anchor Correction
    {
        const int32_t N = 60;
        std::vector<double> ts(static_cast<size_t>(N));
        std::vector<float> zero(static_cast<size_t>(N), 0.0f);
        std::vector<int32_t> offsets;
        std::vector<NVMTDetection> dets;
        std::vector<float> descs;
        offsets.push_back(0);

        float identicalUniform[NVMT_DESC_DIM];
        makeUnitDescriptor(2, identicalUniform);

        // Two dancers with IDENTICAL uniforms cross dead-center at frame 30
        auto dancerA_X = [](int32_t f) -> float { return 0.25f + 0.50f * (static_cast<float>(f) / 59.0f); };
        auto dancerB_X = [](int32_t f) -> float { return 0.75f - 0.50f * (static_cast<float>(f) / 59.0f); };

        for (int32_t f = 0; f < N; ++f) {
            ts[static_cast<size_t>(f)] = static_cast<double>(f) / 15.0;
            NVMTDetection a{ dancerA_X(f), 0.50f, 0.14f, 0.34f, 0.33f, 0.90f, 1, 0 };
            NVMTDetection b{ dancerB_X(f), 0.50f, 0.14f, 0.34f, 0.33f, 0.90f, 1, 0 };
            dets.push_back(a);
            dets.push_back(b);
            descs.insert(descs.end(), identicalUniform, identicalUniform + NVMT_DESC_DIM);
            descs.insert(descs.end(), identicalUniform, identicalUniform + NVMT_DESC_DIM);
            offsets.push_back(static_cast<int32_t>(dets.size()));
        }

        // User anchors dancer A at frame 5 AND adds correction anchor on dancer B (or A) at frame 50!
        // Here we intentionally anchor A at frame 5 and B at frame 50 to prove Multi-Anchor hard-pins BOTH halves!
        NVMTAnchor anchors[2]{};
        anchors[0] = { 5, 0, dancerA_X(5), 0.50f, 0.14f, 0.34f, 0.33f, 1 };
        anchors[1] = { 50, 1, dancerB_X(50), 0.50f, 0.14f, 0.34f, 0.33f, 1 };
        float ancDescs[NVMT_DESC_DIM * 2];
        std::memcpy(ancDescs, identicalUniform, sizeof(identicalUniform));
        std::memcpy(ancDescs + NVMT_DESC_DIM, identicalUniform, sizeof(identicalUniform));

        std::vector<NVMTTrackSample> track(static_cast<size_t>(N));
        NVMTTrackDiagnostics diag{};
        const bool ok = nvmt_associate_bidirectional(
            N, ts.data(), zero.data(), zero.data(),
            offsets.data(), dets.data(), descs.data(),
            2, anchors, ancDescs,
            track.data(), &diag
        );
        assert(ok);
        assert(std::fabs(track[5].cx - dancerA_X(5)) < 1e-4f);
        assert(std::fabs(track[50].cx - dancerB_X(50)) < 1e-4f);
        assert(std::fabs(track[58].cx - dancerB_X(58)) < 0.02f);
    }

    // 3. Long Exit (> 2.2s) -> clean LOST_HOLD
    {
        const int32_t N = 50;
        std::vector<double> ts(static_cast<size_t>(N));
        std::vector<float> zero(static_cast<size_t>(N), 0.0f);
        std::vector<int32_t> offsets;
        std::vector<NVMTDetection> dets;
        offsets.push_back(0);

        for (int32_t f = 0; f < N; ++f) {
            ts[static_cast<size_t>(f)] = static_cast<double>(f) / 15.0;
            if (f < 10) {
                dets.push_back({ 0.45f, 0.50f, 0.16f, 0.36f, 0.32f, 0.92f, 1, 0 });
            }
            offsets.push_back(static_cast<int32_t>(dets.size()));
        }
        NVMTAnchor anc{ 2, 0, 0.45f, 0.50f, 0.16f, 0.36f, 0.32f, 1 };
        std::vector<NVMTTrackSample> track(static_cast<size_t>(N));
        NVMTTrackDiagnostics diag{};
        const bool ok = nvmt_associate_bidirectional(
            N, ts.data(), zero.data(), zero.data(),
            offsets.data(), dets.data(), nullptr,
            1, &anc, nullptr,
            track.data(), &diag
        );
        assert(ok);
        assert(diag.lostCount >= 10);
        assert(track[N - 1].state == NVMT_STATE_LOST_HOLD);
    }

    std::printf("[PASS] testBidirectionalAssociationOcclusionAndMultiAnchor\n");
}

static void testUnifiedL1CameraPathPCHIPAndZoomCap() {
    // 1. Tripod lock jitter suppression (cinema mode reduces noisy stationary target variance > 6x)
    {
        const int32_t N = 120;
        std::vector<NVMTTrackSample> track(static_cast<size_t>(N));
        for (int32_t i = 0; i < N; ++i) {
            const float jitter = 0.018f * std::sin(static_cast<float>(i) * 1.9f);
            track[static_cast<size_t>(i)] = {
                static_cast<double>(i) / 15.0,
                0.50f + jitter,
                0.50f - jitter * 0.7f,
                0.18f,
                0.38f,
                0.31f,
                0.95f,
                NVMT_STATE_LOCKED,
                0
            };
        }
        NVMTPathConfig cfg{
            1920.0f, 1080.0f,
            1080.0f, 1920.0f,
            0.36f, 594.0f, 0.14f, 0.065f,
            NVMT_SMOOTH_CINEMA, 1
        };
        std::vector<NVMTCameraSample> path(static_cast<size_t>(N));
        int32_t hitCap = 0;
        assert(nvmt_solve_l1_camera_path(N, track.data(), &cfg, path.data(), &hitCap));

        double rawVar = 0.0, smoothVar = 0.0;
        for (int32_t i = 10; i < N - 10; ++i) {
            const double dxRaw = static_cast<double>(track[static_cast<size_t>(i)].cx - 0.50f);
            const double dxCam = static_cast<double>(path[static_cast<size_t>(i)].cx - 0.50f);
            rawVar += dxRaw * dxRaw;
            smoothVar += dxCam * dxCam;
        }
        assert(smoothVar < rawVar / 6.0);
    }

    // 2. Source-Pixel Zoom Cap strictly enforced on tiny distant subject (1080p landscape -> 9:16)
    {
        const int32_t N = 60;
        std::vector<NVMTTrackSample> track(static_cast<size_t>(N));
        for (int32_t i = 0; i < N; ++i) {
            track[static_cast<size_t>(i)] = {
                static_cast<double>(i) / 15.0,
                0.50f, 0.50f,
                0.04f, 0.08f, // Tiny distant subject
                0.46f, 0.90f, NVMT_STATE_LOCKED, 0
            };
        }
        NVMTPathConfig cfg{
            1920.0f, 1080.0f,
            1080.0f, 1920.0f,
            0.50f, 594.0f, 0.14f, 0.065f,
            NVMT_SMOOTH_CINEMA, 1
        };
        std::vector<NVMTCameraSample> path(static_cast<size_t>(N));
        int32_t hitCap = 0;
        assert(nvmt_solve_l1_camera_path(N, track.data(), &cfg, path.data(), &hitCap));
        assert(hitCap == 1);
        for (int32_t i = 0; i < N; ++i) {
            const float cropSrcW = path[static_cast<size_t>(i)].cropW * cfg.srcWidth;
            const float cropSrcH = path[static_cast<size_t>(i)].cropH * cfg.srcHeight;
            const float cropShort = std::min(cropSrcW, cropSrcH);
            assert(cropShort >= 593.0f);
        }
    }

    // 3. Lead Room (rightward motion shifts camera slightly ahead) + Edge PCHIP Hard [0, 1] Clamp
    {
        const int32_t N = 90;
        std::vector<NVMTTrackSample> track(static_cast<size_t>(N));
        for (int32_t i = 0; i < N; ++i) {
            const float u = static_cast<float>(i) / static_cast<float>(N - 1);
            // Sweep all the way from far left edge (0.02) to far right edge (0.98) with uneven VFR timestamps
            const double vfrTime = static_cast<double>(i) / 15.0 + 0.008 * std::sin(static_cast<double>(i));
            track[static_cast<size_t>(i)] = {
                vfrTime,
                0.02f + 0.96f * u,
                0.15f + 0.70f * u,
                0.15f,
                0.32f,
                (0.15f + 0.70f * u) - 0.16f,
                0.92f,
                NVMT_STATE_LOCKED,
                0
            };
        }
        NVMTPathConfig cfg{
            3840.0f, 2160.0f,
            1080.0f, 1920.0f,
            0.36f, 594.0f, 0.14f, 0.075f,
            NVMT_SMOOTH_CINEMA, 1
        };
        std::vector<NVMTCameraSample> path(static_cast<size_t>(N));
        int32_t hitCap = 0;
        assert(nvmt_solve_l1_camera_path(N, track.data(), &cfg, path.data(), &hitCap));

        // Mid-sweep rightward lead room check: camera center should stay cleanly ahead of or near moving target
        const float midCamX = path[45].cx;
        const float midTargetX = track[45].cx;
        assert(midCamX > midTargetX - 0.01f);

        // Sweep 500 dense VFR query timestamps from before t=0 to beyond t=end -> ZERO out-of-bounds pixels!
        const float srcAspect = cfg.srcWidth / cfg.srcHeight;
        const float outAspect = cfg.outWidth / cfg.outHeight;
        for (int q = -10; q <= 510; ++q) {
            const double tq = (static_cast<double>(q) / 500.0) * track.back().timestamp;
            float cx = 0.0f, cy = 0.0f, cw = 0.0f, ch = 0.0f;
            nvmt_evaluate_camera_path_pchip(N, path.data(), tq, srcAspect, outAspect, &cx, &cy, &cw, &ch);
            assert(std::isfinite(cx) && std::isfinite(cy) && std::isfinite(cw) && std::isfinite(ch));
            assert(cw > 0.01f && cw <= 1.0001f);
            assert(ch > 0.01f && ch <= 1.0001f);
            assert(cx - cw * 0.5f >= -1e-4f);
            assert(cy - ch * 0.5f >= -1e-4f);
            assert(cx + cw * 0.5f <= 1.0f + 1e-4f);
            assert(cy + ch * 0.5f <= 1.0f + 1e-4f);
        }
    }

    // 4. 10,000-Frame Stress Test (O(N) Banded Cholesky Latency & Zero-NaN Guarantee)
    {
        const int32_t N = 10000;
        std::vector<NVMTTrackSample> track(static_cast<size_t>(N));
        for (int32_t i = 0; i < N; ++i) {
            const float t = static_cast<float>(i) / 15.0f;
            track[static_cast<size_t>(i)] = {
                static_cast<double>(t),
                0.50f + 0.25f * std::sin(t * 0.6f),
                0.50f + 0.10f * std::cos(t * 0.4f),
                0.15f,
                0.35f,
                0.32f,
                0.90f,
                NVMT_STATE_LOCKED,
                0
            };
        }
        NVMTPathConfig cfg{
            1920.0f, 1080.0f,
            1080.0f, 1920.0f,
            0.36f, 594.0f, 0.14f, 0.065f,
            NVMT_SMOOTH_CINEMA, 1
        };
        std::vector<NVMTCameraSample> path(static_cast<size_t>(N));
        int32_t hitCap = 0;

        const auto t0 = std::chrono::steady_clock::now();
        assert(nvmt_solve_l1_camera_path(N, track.data(), &cfg, path.data(), &hitCap));
        const auto t1 = std::chrono::steady_clock::now();
        const double ms = std::chrono::duration<double, std::milli>(t1 - t0).count();

        for (int32_t i = 0; i < N; ++i) {
            assert(std::isfinite(path[static_cast<size_t>(i)].cx));
            assert(std::isfinite(path[static_cast<size_t>(i)].cy));
            assert(std::isfinite(path[static_cast<size_t>(i)].cropW));
            assert(std::isfinite(path[static_cast<size_t>(i)].cropH));
            assert(path[static_cast<size_t>(i)].cx - path[static_cast<size_t>(i)].cropW * 0.5f >= -1e-4f);
            assert(path[static_cast<size_t>(i)].cx + path[static_cast<size_t>(i)].cropW * 0.5f <= 1.0f + 1e-4f);
        }
        assert(ms < 1500.0); // Generous CI headroom; typically ~8-35ms on Apple Silicon
        std::printf("[PASS] testUnifiedL1CameraPathPCHIPAndZoomCap (10,000-frame solve=%.2f ms)\n", ms);
    }
}

static void testRealMovingTargetFollowAccuracy() {
    // Reproduces a 6-second 4K portrait clip with a small object oscillating rapidly in 2D
    // (catches over-regularization / Huber bricking so the camera ALWAYS follows moving targets!)
    const int32_t N = 90;
    std::vector<NVMTTrackSample> track(static_cast<size_t>(N));
    for (int32_t i = 0; i < N; ++i) {
        const double t = static_cast<double>(i) / 15.0;
        const float cx = 0.50f + 0.28f * static_cast<float>(std::sin(2.0 * 3.14159265 * 0.42 * t));
        const float cy = 0.50f + 0.18f * static_cast<float>(std::cos(2.0 * 3.14159265 * 0.33 * t));
        track[static_cast<size_t>(i)] = { t, cx, cy, 0.16f, 0.14f, -1.0f, 0.92f, NVMT_STATE_LOCKED, 0 };
    }

    for (int32_t mode = 0; mode <= 1; ++mode) {
        NVMTPathConfig cfg{
            2160.0f, 3840.0f,
            2160.0f, 3840.0f,
            0.36f, 691.2f, 0.0f, 0.03f,
            mode, 0
        };
        std::vector<NVMTCameraSample> path(static_cast<size_t>(N));
        int32_t hitCap = 0;
        assert(nvmt_solve_l1_camera_path(N, track.data(), &cfg, path.data(), &hitCap));

        float minCamX = 1.0f, maxCamX = 0.0f;
        double sumErrX = 0.0;
        double maxErrX = 0.0;
        for (int32_t i = 0; i < N; ++i) {
            const float camX = path[static_cast<size_t>(i)].cx;
            const float camY = path[static_cast<size_t>(i)].cy;
            const float cw = path[static_cast<size_t>(i)].cropW;
            const float ch = path[static_cast<size_t>(i)].cropH;
            minCamX = std::min(minCamX, camX);
            maxCamX = std::max(maxCamX, camX);

            // Must zoom cleanly into the 4K portrait subject (not stuck at 1.0 full-frame)
            assert(cw <= 0.62f && ch <= 0.62f);

            // Subject center must stay comfortably inside crop on EVERY frame
            const float sx = track[static_cast<size_t>(i)].cx;
            const float sy = track[static_cast<size_t>(i)].cy;
            assert(sx >= camX - cw * 0.44f && sx <= camX + cw * 0.44f);
            assert(sy >= camY - ch * 0.44f && sy <= camY + ch * 0.44f);

            const double ex = std::fabs(static_cast<double>(camX - sx));
            sumErrX += ex;
            maxErrX = std::max(maxErrX, ex);
        }
        const double meanErrX = sumErrX / static_cast<double>(N);
        assert((maxCamX - minCamX) >= 0.36f); // Camera genuinely pans back and forth!
        assert(meanErrX < (mode == NVMT_SMOOTH_TIGHT ? 0.018 : 0.035));
        assert(maxErrX < (mode == NVMT_SMOOTH_TIGHT ? 0.050 : 0.085));
        std::printf(
            "[PASS] testRealMovingTargetFollowAccuracy (mode=%d, spanX=%.3f, meanErr=%.4f, maxErr=%.4f)\n",
            mode, maxCamX - minCamX, meanErrX, maxErrX
        );
    }
}

static void testBidirectionalVisualPatchZNCCOnArbitraryObject() {
    // Reproduces an arbitrary non-COCO toy camera on a textured wood-grain table with ZERO YOLO detections!
    const int32_t N = 45;
    const int32_t W = 160;
    const int32_t H = 240;
    std::vector<uint8_t> frames(static_cast<size_t>(N * W * H), 0);
    std::vector<float> trueCx(static_cast<size_t>(N), 0.5f);
    std::vector<float> trueCy(static_cast<size_t>(N), 0.5f);
    std::vector<float> zeroGmc(static_cast<size_t>(N), 0.0f);

    const float objW = 30.0f;
    const float objH = 26.0f;

    for (int32_t f = 0; f < N; ++f) {
        const float u = static_cast<float>(f) / static_cast<float>(N - 1);
        const float ox = 42.0f + 74.0f * std::sin(u * 3.14159265f) + 12.0f * u;
        const float oy = 68.0f + 98.0f * u;
        trueCx[static_cast<size_t>(f)] = ox / static_cast<float>(W);
        trueCy[static_cast<size_t>(f)] = oy / static_cast<float>(H);

        uint8_t* img = frames.data() + static_cast<size_t>(f * W * H);
        for (int32_t y = 0; y < H; ++y) {
            for (int32_t x = 0; x < W; ++x) {
                // Wood-grain striped desk background
                const float grain = 115.0f + 18.0f * std::sin(static_cast<float>(x) * 0.45f + static_cast<float>(y) * 0.06f)
                                           + 8.0f * std::cos(static_cast<float>(x) * 0.18f - static_cast<float>(y) * 0.11f);
                float val = grain;

                // Paint retro mini camera object (bright top strip, dark center lens ring, mid-green body)
                const float dx = static_cast<float>(x) - ox;
                const float dy = static_cast<float>(y) - oy;
                if (std::fabs(dx) <= objW * 0.5f && std::fabs(dy) <= objH * 0.5f) {
                    const float r = std::hypot(dx, dy - 2.0f);
                    if (dy < -objH * 0.16f) {
                        val = (dx > objW * 0.15f) ? 185.0f : 238.0f; // White top + shutter dot
                    } else if (r < 6.0f) {
                        val = 22.0f; // Dark circular lens
                    } else if (r < 8.5f) {
                        val = 215.0f; // Bright lens rim
                    } else {
                        val = 108.0f; // Olive body
                    }
                }
                img[static_cast<size_t>(y * W + x)] = static_cast<uint8_t>(std::clamp(val, 0.0f, 255.0f));
            }
        }
    }

    // Anchor strictly at the MIDDLE frame (22) -> exercises BOTH backward (22->0) and forward (22->44) visual ZNCC!
    const int32_t anchorIdx = 22;
    std::vector<NVMTDetection> visualDets(static_cast<size_t>(N));
    const bool ok = nvmt_track_visual_patch_bidirectional(
        N, frames.data(), W, H,
        zeroGmc.data(), zeroGmc.data(),
        anchorIdx,
        trueCx[static_cast<size_t>(anchorIdx)],
        trueCy[static_cast<size_t>(anchorIdx)],
        objW / static_cast<float>(W),
        objH / static_cast<float>(H),
        0,
        visualDets.data()
    );
    assert(ok);

    int32_t locked = 0;
    double errSum = 0.0;
    double errMax = 0.0;
    for (int32_t f = 0; f < N; ++f) {
        assert(visualDets[static_cast<size_t>(f)].confidence >= 0.40f);
        ++locked;
        const double err = std::hypot(
            static_cast<double>(visualDets[static_cast<size_t>(f)].cx - trueCx[static_cast<size_t>(f)]),
            static_cast<double>(visualDets[static_cast<size_t>(f)].cy - trueCy[static_cast<size_t>(f)])
        );
        errSum += err;
        errMax = std::max(errMax, err);
    }
    const double errMean = errSum / static_cast<double>(N);
    assert(locked == N);
    assert(errMean < 0.015);
    assert(errMax < 0.035);

    std::printf(
        "[PASS] testBidirectionalVisualPatchZNCCOnArbitraryObject (locked=%d/%d, meanErr=%.4f, maxErr=%.4f)\n",
        locked, N, errMean, errMax
    );
}

} // namespace

int main() {
    testDownsampleAll8EXIFOrientations();
    testNV12DescriptorAndCosineDistance();
    testPyramidalGMCWithOutlierRejection();
    testBidirectionalAssociationOcclusionAndMultiAnchor();
    testUnifiedL1CameraPathPCHIPAndZoomCap();
    testRealMovingTargetFollowAccuracy();
    testBidirectionalVisualPatchZNCCOnArbitraryObject();
    std::printf("ALL NativeVideoMotionTracker C++20 REGRESSIONS PASSED!\n");
    return 0;
}
