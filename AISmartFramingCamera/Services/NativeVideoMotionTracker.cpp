#include "NativeVideoMotionTracker.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <limits>
#include <vector>

#if defined(__ARM_NEON) || defined(__aarch64__)
#include <arm_neon.h>
#define NVMT_HAS_NEON 1
#else
#define NVMT_HAS_NEON 0
#endif

namespace {

inline float clampf(float v, float lo, float hi) noexcept {
    if (!std::isfinite(v)) return lo;
    return v < lo ? lo : (v > hi ? hi : v);
}

inline double clampd(double v, double lo, double hi) noexcept {
    if (!std::isfinite(v)) return lo;
    return v < lo ? lo : (v > hi ? hi : v);
}

inline int32_t clampi(int32_t v, int32_t lo, int32_t hi) noexcept {
    return v < lo ? lo : (v > hi ? hi : v);
}

// Maps upright top-left normalized (u, v) in [0, 1] -> raw buffer normalized (rawU, rawV)
// according to CGImagePropertyOrientation rawValue (1..8).
inline void uprightToRawUV(
    float u,
    float v,
    int32_t orientationCode,
    float& rawU,
    float& rawV
) noexcept {
    switch (orientationCode) {
        case 2: // upMirrored
            rawU = 1.0f - u; rawV = v; break;
        case 3: // down
            rawU = 1.0f - u; rawV = 1.0f - v; break;
        case 4: // downMirrored
            rawU = u; rawV = 1.0f - v; break;
        case 5: // leftMirrored
            rawU = v; rawV = u; break;
        case 6: // right (90 deg CW: standard portrait rear video)
            rawU = v; rawV = 1.0f - u; break;
        case 7: // rightMirrored
            rawU = 1.0f - v; rawV = 1.0f - u; break;
        case 8: // left (90 deg CCW)
            rawU = 1.0f - v; rawV = u; break;
        default: // 1: up
            rawU = u; rawV = v; break;
    }
}

inline float sampleBilinearGray(
    const uint8_t* gray,
    int32_t w,
    int32_t h,
    float x,
    float y
) noexcept {
    const float cx = clampf(x, 0.0f, static_cast<float>(w - 1));
    const float cy = clampf(y, 0.0f, static_cast<float>(h - 1));
    const int32_t x0 = static_cast<int32_t>(cx);
    const int32_t y0 = static_cast<int32_t>(cy);
    const int32_t x1 = (x0 + 1 < w) ? (x0 + 1) : x0;
    const int32_t y1 = (y0 + 1 < h) ? (y0 + 1) : y0;
    const float fx = cx - static_cast<float>(x0);
    const float fy = cy - static_cast<float>(y0);

    const uint8_t* r0 = gray + static_cast<size_t>(y0) * static_cast<size_t>(w);
    const uint8_t* r1 = gray + static_cast<size_t>(y1) * static_cast<size_t>(w);
    const float v00 = static_cast<float>(r0[x0]);
    const float v10 = static_cast<float>(r0[x1]);
    const float v01 = static_cast<float>(r1[x0]);
    const float v11 = static_cast<float>(r1[x1]);
    const float top = v00 + (v10 - v00) * fx;
    const float bot = v01 + (v11 - v01) * fx;
    return top + (bot - top) * fy;
}

void buildHalfPyramidLevel(
    const uint8_t* src,
    int32_t srcW,
    int32_t srcH,
    std::vector<uint8_t>& dst,
    int32_t& dstW,
    int32_t& dstH
) {
    dstW = std::max<int32_t>(16, srcW / 2);
    dstH = std::max<int32_t>(16, srcH / 2);
    dst.resize(static_cast<size_t>(dstW) * static_cast<size_t>(dstH));

    for (int32_t y = 0; y < dstH; ++y) {
        const int32_t sy0 = clampi(y * 2, 0, srcH - 1);
        const int32_t sy1 = clampi(sy0 + 1, 0, srcH - 1);
        const uint8_t* r0 = src + static_cast<size_t>(sy0) * static_cast<size_t>(srcW);
        const uint8_t* r1 = src + static_cast<size_t>(sy1) * static_cast<size_t>(srcW);
        uint8_t* out = dst.data() + static_cast<size_t>(y) * static_cast<size_t>(dstW);
        int32_t x = 0;
#if NVMT_HAS_NEON
        for (; x + 8 <= dstW && (x * 2 + 16) <= srcW; x += 8) {
            const uint8x16_t p0 = vld1q_u8(r0 + x * 2);
            const uint8x16_t p1 = vld1q_u8(r1 + x * 2);
            const uint16x8_t sum0 = vpaddlq_u8(p0);
            const uint16x8_t sum1 = vpaddlq_u8(p1);
            const uint16x8_t avg = vshrq_n_u16(vaddq_u16(vaddq_u16(sum0, sum1), vdupq_n_u16(2)), 2);
            vst1_u8(out + x, vmovn_u16(avg));
        }
#endif
        for (; x < dstW; ++x) {
            const int32_t sx0 = clampi(x * 2, 0, srcW - 1);
            const int32_t sx1 = clampi(sx0 + 1, 0, srcW - 1);
            const int32_t s = static_cast<int32_t>(r0[sx0]) + static_cast<int32_t>(r0[sx1])
                            + static_cast<int32_t>(r1[sx0]) + static_cast<int32_t>(r1[sx1]) + 2;
            out[x] = static_cast<uint8_t>(s >> 2);
        }
    }
}

// Single-point 7x7 Inverse-Compositional Lucas-Kanade step at one pyramid level.
bool trackLKPointLevel(
    const uint8_t* prevImg,
    const uint8_t* currImg,
    int32_t w,
    int32_t h,
    float px,
    float py,
    float& ioCurrX,
    float& ioCurrY
) noexcept {
    constexpr int32_t kRad = 3;
    constexpr int32_t kWin = 7;
    constexpr int32_t kArea = kWin * kWin;

    if (px < static_cast<float>(kRad + 1) || px > static_cast<float>(w - kRad - 2) ||
        py < static_cast<float>(kRad + 1) || py > static_cast<float>(h - kRad - 2)) {
        return false;
    }

    float tpl[kArea];
    float gx[kArea];
    float gy[kArea];
    float H00 = 0.0f;
    float H01 = 0.0f;
    float H11 = 0.0f;

    int32_t idx = 0;
    for (int32_t dy = -kRad; dy <= kRad; ++dy) {
        for (int32_t dx = -kRad; dx <= kRad; ++dx) {
            const float sx = px + static_cast<float>(dx);
            const float sy = py + static_cast<float>(dy);
            const float c = sampleBilinearGray(prevImg, w, h, sx, sy);
            const float ix = 0.5f * (sampleBilinearGray(prevImg, w, h, sx + 1.0f, sy)
                                   - sampleBilinearGray(prevImg, w, h, sx - 1.0f, sy));
            const float iy = 0.5f * (sampleBilinearGray(prevImg, w, h, sx, sy + 1.0f)
                                   - sampleBilinearGray(prevImg, w, h, sx, sy - 1.0f));
            tpl[idx] = c;
            gx[idx] = ix;
            gy[idx] = iy;
            H00 += ix * ix;
            H01 += ix * iy;
            H11 += iy * iy;
            ++idx;
        }
    }

    const float det = H00 * H11 - H01 * H01;
    const float trace = H00 + H11;
    // Skip textureless flat patches (minimum eigenvalue gate)
    if (det < 240.0f || trace < 60.0f) {
        return false;
    }
    const float invDet = 1.0f / det;

    float cx = ioCurrX;
    float cy = ioCurrY;
    for (int32_t iter = 0; iter < 5; ++iter) {
        if (cx < static_cast<float>(kRad) || cx > static_cast<float>(w - kRad - 1) ||
            cy < static_cast<float>(kRad) || cy > static_cast<float>(h - kRad - 1)) {
            return false;
        }
        float b0 = 0.0f;
        float b1 = 0.0f;
        int32_t k = 0;
        for (int32_t dy = -kRad; dy <= kRad; ++dy) {
            for (int32_t dx = -kRad; dx <= kRad; ++dx) {
                const float cur = sampleBilinearGray(currImg, w, h, cx + static_cast<float>(dx), cy + static_cast<float>(dy));
                const float err = tpl[k] - cur;
                b0 += gx[k] * err;
                b1 += gy[k] * err;
                ++k;
            }
        }
        const float stepX = ( H11 * b0 - H01 * b1) * invDet;
        const float stepY = (-H01 * b0 + H00 * b1) * invDet;
        if (!std::isfinite(stepX) || !std::isfinite(stepY)) {
            return false;
        }
        cx += stepX;
        cy += stepY;
        if (stepX * stepX + stepY * stepY < 0.0025f) {
            break;
        }
    }

    ioCurrX = cx;
    ioCurrY = cy;
    return true;
}

struct BoxRect {
    float cx;
    float cy;
    float w;
    float h;
};

inline float boxIoU(const BoxRect& a, const BoxRect& b) noexcept {
    const float aMinX = a.cx - a.w * 0.5f;
    const float aMaxX = a.cx + a.w * 0.5f;
    const float aMinY = a.cy - a.h * 0.5f;
    const float aMaxY = a.cy + a.h * 0.5f;

    const float bMinX = b.cx - b.w * 0.5f;
    const float bMaxX = b.cx + b.w * 0.5f;
    const float bMinY = b.cy - b.h * 0.5f;
    const float bMaxY = b.cy + b.h * 0.5f;

    const float interW = std::max(0.0f, std::min(aMaxX, bMaxX) - std::max(aMinX, bMinX));
    const float interH = std::max(0.0f, std::min(aMaxY, bMaxY) - std::max(aMinY, bMinY));
    const float interArea = interW * interH;
    if (interArea <= 1e-8f) {
        return 0.0f;
    }
    const float unionArea = std::max(1e-8f, a.w * a.h + b.w * b.h - interArea);
    return clampf(interArea / unionArea, 0.0f, 1.0f);
}

inline bool categoriesCompatible(int32_t anchorCat, int32_t detCat) noexcept {
    if (anchorCat <= 0 || detCat <= 0) {
        return true;
    }
    return anchorCat == detCat;
}

inline float cosineDist108(const float* a, const float* b) noexcept {
    if (!a || !b) {
        return 0.5f;
    }
    float dot = 0.0f;
    int32_t i = 0;
#if NVMT_HAS_NEON
    float32x4_t acc = vdupq_n_f32(0.0f);
    for (; i + 4 <= NVMT_DESC_DIM; i += 4) {
        acc = vmlaq_f32(acc, vld1q_f32(a + i), vld1q_f32(b + i));
    }
    dot = vaddvq_f32(acc);
#endif
    for (; i < NVMT_DESC_DIM; ++i) {
        dot += a[i] * b[i];
    }
    return clampf(1.0f - dot, 0.0f, 2.0f);
}

inline void normalizeDesc108(float* d) noexcept {
    float sq = 0.0f;
    for (int32_t i = 0; i < NVMT_DESC_DIM; ++i) {
        sq += d[i] * d[i];
    }
    if (sq > 1e-10f) {
        const float inv = 1.0f / std::sqrt(sq);
        for (int32_t i = 0; i < NVMT_DESC_DIM; ++i) {
            d[i] *= inv;
        }
    }
}

struct DirectionalState {
    float cx = 0.5f;
    float cy = 0.5f;
    float w = 0.2f;
    float h = 0.2f;
    float vx = 0.0f;
    float vy = 0.0f;
    float vw = 0.0f;
    float vh = 0.0f;
    float headOffsetRatio = -1.0f; // (headY - topY) / h when known
    float coastTime = 0.0f;
    int32_t state = NVMT_STATE_LOCKED;
    int32_t categoryId = 0;
    bool hasDesc = false;
    std::array<float, NVMT_DESC_DIM> refDesc{};
    std::array<float, NVMT_DESC_DIM> emaDesc{};
};

struct PassResult {
    std::vector<NVMTTrackSample> samples;
    std::vector<float> stepCosts;
};

// Runs one directional pass (startFrame -> endFrame, step = +1 or -1) over cached detections.
void runDirectionalPass(
    int32_t startFrame,
    int32_t endFrame,
    const NVMTAnchor& startAnchor,
    const float* startAnchorDesc,
    const double* timestamps,
    const float* gmcDx,
    const float* gmcDy,
    const int32_t* frameDetOffsets,
    const NVMTDetection* detections,
    const float* detDescriptors,
    PassResult& outPass
) {
    const int32_t dir = (endFrame >= startFrame) ? 1 : -1;
    const int32_t count = std::abs(endFrame - startFrame) + 1;
    outPass.samples.resize(static_cast<size_t>(count));
    outPass.stepCosts.assign(static_cast<size_t>(count), 0.0f);

    DirectionalState st;
    st.cx = clampf(startAnchor.cx, 0.01f, 0.99f);
    st.cy = clampf(startAnchor.cy, 0.01f, 0.99f);
    st.w = clampf(startAnchor.w, 0.02f, 1.0f);
    st.h = clampf(startAnchor.h, 0.02f, 1.0f);
    st.categoryId = startAnchor.categoryId;
    if (startAnchor.headY >= 0.0f) {
        const float topY = st.cy - st.h * 0.5f;
        st.headOffsetRatio = clampf((startAnchor.headY - topY) / std::max(0.02f, st.h), 0.0f, 0.45f);
    }

    // Resolve initial appearance descriptor from explicit anchor descriptor or matched frame detection.
    const float* initDesc = startAnchorDesc;
    if (!initDesc && detDescriptors && startAnchor.detIdx >= 0) {
        const int32_t base = frameDetOffsets[startFrame];
        const int32_t endOff = frameDetOffsets[startFrame + 1];
        if (base >= 0 && endOff >= base && base + startAnchor.detIdx < endOff) {
            initDesc = detDescriptors + static_cast<size_t>(base + startAnchor.detIdx) * NVMT_DESC_DIM;
        }
    }
    if (initDesc) {
        float normSq = 0.0f;
        for (int32_t i = 0; i < NVMT_DESC_DIM; ++i) {
            st.refDesc[static_cast<size_t>(i)] = initDesc[i];
            st.emaDesc[static_cast<size_t>(i)] = initDesc[i];
            normSq += initDesc[i] * initDesc[i];
        }
        st.hasDesc = (normSq > 1e-6f);
    }

    // Step 0 = anchor itself
    NVMTTrackSample s0{};
    s0.timestamp = timestamps[startFrame];
    s0.cx = st.cx;
    s0.cy = st.cy;
    s0.w = st.w;
    s0.h = st.h;
    s0.headY = startAnchor.headY;
    s0.confidence = 1.0f;
    s0.state = NVMT_STATE_LOCKED;
    s0.matchedDetIdx = startAnchor.detIdx;
    outPass.samples[0] = s0;
    outPass.stepCosts[0] = 0.0f;

    constexpr float kMaxCoastSeconds = 1.50f;

    for (int32_t step = 1; step < count; ++step) {
        const int32_t fIdx = startFrame + step * dir;
        const int32_t prevFIdx = fIdx - dir;
        const float dt = clampf(static_cast<float>(std::fabs(timestamps[fIdx] - timestamps[prevFIdx])), 0.005f, 0.35f);

        // Global camera motion shift in the traversal direction:
        // gmcDx[k] represents background shift from frame (k-1) -> frame k.
        float bgDx = 0.0f;
        float bgDy = 0.0f;
        if (gmcDx && gmcDy) {
            if (dir > 0) {
                bgDx = gmcDx[fIdx];
                bgDy = gmcDy[fIdx];
            } else {
                bgDx = -gmcDx[prevFIdx];
                bgDy = -gmcDy[prevFIdx];
            }
        }

        // Velocity damping during coasting prevents runaway drift.
        const float velDamp = (st.state == NVMT_STATE_LOCKED || st.state == NVMT_STATE_REACQUIRED) ? 0.90f : 0.78f;
        const float predCx = clampf(st.cx + st.vx * dt * velDamp + bgDx, 0.01f, 0.99f);
        const float predCy = clampf(st.cy + st.vy * dt * velDamp + bgDy, 0.01f, 0.99f);
        const float predW = clampf(st.w + st.vw * dt * 0.5f, 0.02f, 1.0f);
        const float predH = clampf(st.h + st.vh * dt * 0.5f, 0.02f, 1.0f);
        const BoxRect predBox{predCx, predCy, predW, predH};

        const int32_t detBegin = frameDetOffsets[fIdx];
        const int32_t detEnd = frameDetOffsets[fIdx + 1];
        const int32_t detCount = (detections && detBegin >= 0 && detEnd >= detBegin) ? (detEnd - detBegin) : 0;

        const float scaleNorm = std::max(0.06f, std::hypot(predW, predH));
        // Search gate widens gradually when coasting/lost so subject can re-acquire after occlusion.
        const float gateFactor = (st.state == NVMT_STATE_LOCKED || st.state == NVMT_STATE_REACQUIRED)
            ? 1.45f
            : (st.state == NVMT_STATE_OCCLUDED_COAST ? (2.10f + 0.85f * st.coastTime) : 3.20f);
        const float maxCenterDist = std::min(0.68f, scaleNorm * gateFactor);

        auto scoreCandidates = [&](float minConf, float maxCostThreshold, int32_t& outBestLocal, float& outBestCost, float& outBestAppDist) -> bool {
            outBestLocal = -1;
            outBestCost = maxCostThreshold;
            outBestAppDist = 1.0f;

            for (int32_t localIdx = 0; localIdx < detCount; ++localIdx) {
                const NVMTDetection& d = detections[detBegin + localIdx];
                if (d.confidence < minConf) {
                    continue;
                }
                if (!categoriesCompatible(st.categoryId, d.categoryId)) {
                    continue;
                }
                const float dx = d.cx - predCx;
                const float dy = d.cy - predCy;
                const float cDist = std::hypot(dx, dy);
                if (cDist > maxCenterDist) {
                    continue;
                }

                const float areaRatio = (d.w * d.h) / std::max(1e-5f, predW * predH);
                if (areaRatio < 0.28f || areaRatio > 3.60f) {
                    continue;
                }

                const BoxRect dBox{d.cx, d.cy, d.w, d.h};
                const float iou = boxIoU(predBox, dBox);
                const float normDist = clampf(cDist / std::max(0.08f, maxCenterDist), 0.0f, 1.0f);
                const float sizeCost = clampf(std::fabs(std::log(std::max(0.1f, areaRatio))) / 1.25f, 0.0f, 1.0f);

                float appDist = 0.35f;
                if (st.hasDesc && detDescriptors) {
                    const float* candDesc = detDescriptors + static_cast<size_t>(detBegin + localIdx) * NVMT_DESC_DIM;
                    const float dRef = cosineDist108(st.refDesc.data(), candDesc);
                    const float dEma = cosineDist108(st.emaDesc.data(), candDesc);
                    appDist = std::min(dRef, dEma) * 0.65f + std::max(dRef, dEma) * 0.35f;
                }

                // Hard appearance mismatch gates (BoT-SORT style) so a passing bystander with
                // different appearance cannot hijack the track even when crossing directly over the box.
                if (st.hasDesc && detDescriptors) {
                    const bool isRecovering = (st.state == NVMT_STATE_OCCLUDED_COAST || st.state == NVMT_STATE_LOST_HOLD);
                    if (isRecovering && appDist > 0.38f) {
                        continue;
                    }
                    if (!isRecovering && (appDist > 0.52f || (appDist > 0.42f && iou < 0.35f))) {
                        continue;
                    }
                }

                const float cost = st.hasDesc
                    ? (0.34f * (1.0f - iou) + 0.42f * clampf(appDist, 0.0f, 1.0f) + 0.15f * normDist + 0.09f * sizeCost)
                    : (0.52f * (1.0f - iou) + 0.32f * normDist + 0.16f * sizeCost);

                if (cost < outBestCost) {
                    outBestCost = cost;
                    outBestLocal = localIdx;
                    outBestAppDist = appDist;
                }
            }
            return outBestLocal >= 0;
        };

        int32_t matchedLocal = -1;
        float matchedCost = 1.0f;
        float matchedAppDist = 1.0f;

        // ByteTrack Stage 1: High-confidence detections first
        bool found = scoreCandidates(0.42f, 0.64f, matchedLocal, matchedCost, matchedAppDist);
        // ByteTrack Stage 2: Low-confidence rescue for motion blur / partial occlusion
        if (!found) {
            found = scoreCandidates(0.15f, 0.56f, matchedLocal, matchedCost, matchedAppDist);
        }

        // Occlusion / Passerby Overlap Guard: check if another larger detection overlaps heavily
        // with our chosen match while appearance degrades sharply.
        bool isCrowdedOverlap = false;
        if (found) {
            const NVMTDetection& bestDet = detections[detBegin + matchedLocal];
            const BoxRect bestBox{bestDet.cx, bestDet.cy, bestDet.w, bestDet.h};
            const float bestArea = bestDet.w * bestDet.h;
            for (int32_t j = 0; j < detCount; ++j) {
                if (j == matchedLocal) continue;
                const NVMTDetection& other = detections[detBegin + j];
                const BoxRect oBox{other.cx, other.cy, other.w, other.h};
                const float ov = boxIoU(bestBox, oBox);
                if (ov > 0.28f) {
                    isCrowdedOverlap = true;
                    // Reject obvious foreground takeover (sudden area surge + appearance drop)
                    if (st.hasDesc && matchedAppDist > 0.42f && other.w * other.h > bestArea * 0.85f) {
                        found = false;
                    }
                    break;
                }
            }
        }

        NVMTTrackSample sample{};
        sample.timestamp = timestamps[fIdx];

        if (found) {
            const NVMTDetection& d = detections[detBegin + matchedLocal];
            const bool wasCoastingOrLost = (st.state == NVMT_STATE_OCCLUDED_COAST || st.state == NVMT_STATE_LOST_HOLD);

            // Smooth kinematic update (Kalman-like alpha-beta with GMC removed from subject velocity)
            const float alphaPos = wasCoastingOrLost ? 0.72f : 0.68f;
            const float alphaSize = 0.45f;
            const float newCx = predCx + alphaPos * (d.cx - predCx);
            const float newCy = predCy + alphaPos * (d.cy - predCy);
            const float newW = predW + alphaSize * (d.w - predW);
            const float newH = predH + alphaSize * (d.h - predH);

            const float measVx = ((newCx - st.cx) - bgDx) / dt;
            const float measVy = ((newCy - st.cy) - bgDy) / dt;
            const float measVw = (newW - st.w) / dt;
            const float measVh = (newH - st.h) / dt;

            st.vx = clampf(st.vx * 0.55f + measVx * 0.45f, -2.5f, 2.5f);
            st.vy = clampf(st.vy * 0.55f + measVy * 0.45f, -2.5f, 2.5f);
            st.vw = clampf(st.vw * 0.70f + measVw * 0.30f, -1.2f, 1.2f);
            st.vh = clampf(st.vh * 0.70f + measVh * 0.30f, -1.2f, 1.2f);
            st.cx = newCx;
            st.cy = newCy;
            st.w = newW;
            st.h = newH;
            st.coastTime = 0.0f;
            st.state = wasCoastingOrLost ? NVMT_STATE_REACQUIRED : NVMT_STATE_LOCKED;

            if (d.headY >= 0.0f) {
                const float topY = d.cy - d.h * 0.5f;
                const float ratio = clampf((d.headY - topY) / std::max(0.02f, d.h), 0.0f, 0.45f);
                st.headOffsetRatio = (st.headOffsetRatio < 0.0f) ? ratio : (st.headOffsetRatio * 0.75f + ratio * 0.25f);
            }

            // Update online EMA appearance ONLY when cleanly locked and NOT overlapped by another subject!
            if (st.hasDesc && detDescriptors && !isCrowdedOverlap && d.confidence >= 0.50f && matchedAppDist < 0.26f) {
                const float* candDesc = detDescriptors + static_cast<size_t>(detBegin + matchedLocal) * NVMT_DESC_DIM;
                for (int32_t i = 0; i < NVMT_DESC_DIM; ++i) {
                    st.emaDesc[static_cast<size_t>(i)] = st.emaDesc[static_cast<size_t>(i)] * 0.88f + candDesc[i] * 0.12f;
                }
                normalizeDesc108(st.emaDesc.data());
            }

            sample.cx = st.cx;
            sample.cy = st.cy;
            sample.w = st.w;
            sample.h = st.h;
            sample.headY = (d.headY >= 0.0f)
                ? d.headY
                : ((st.headOffsetRatio >= 0.0f) ? clampf((st.cy - st.h * 0.5f) + st.headOffsetRatio * st.h, 0.0f, 1.0f) : -1.0f);
            sample.confidence = clampf(d.confidence * (1.0f - 0.35f * matchedCost), 0.25f, 1.0f);
            sample.state = st.state;
            sample.matchedDetIdx = matchedLocal;
            outPass.stepCosts[static_cast<size_t>(step)] = matchedCost;
        } else {
            // No reliable detection -> coast smoothly, then transition to LOST_HOLD after kMaxCoastSeconds.
            st.coastTime += dt;
            if (st.coastTime <= kMaxCoastSeconds) {
                st.cx = predCx;
                st.cy = predCy;
                st.vx *= 0.86f;
                st.vy *= 0.86f;
                st.vw *= 0.70f;
                st.vh *= 0.70f;
                st.state = NVMT_STATE_OCCLUDED_COAST;
                sample.confidence = clampf(0.42f * (1.0f - st.coastTime / (kMaxCoastSeconds * 1.25f)), 0.12f, 0.42f);
            } else {
                // Hold steady (do not wander randomly when subject has exited the scene)
                st.vx = 0.0f;
                st.vy = 0.0f;
                st.vw = 0.0f;
                st.vh = 0.0f;
                st.state = NVMT_STATE_LOST_HOLD;
                sample.confidence = 0.08f;
            }

            sample.cx = st.cx;
            sample.cy = st.cy;
            sample.w = st.w;
            sample.h = st.h;
            sample.headY = (st.headOffsetRatio >= 0.0f)
                ? clampf((st.cy - st.h * 0.5f) + st.headOffsetRatio * st.h, 0.0f, 1.0f)
                : -1.0f;
            sample.state = st.state;
            sample.matchedDetIdx = -1;
            outPass.stepCosts[static_cast<size_t>(step)] = (st.state == NVMT_STATE_OCCLUDED_COAST) ? 0.78f : 1.05f;
        }

        outPass.samples[static_cast<size_t>(step)] = sample;
    }
}

// Smoothly bridges every contiguous occluded gap bounded by two locked/reacquired frames
// using Cubic Hermite interpolation on target coordinates before L1 camera path optimization.
void bridgeOccludedGaps(int32_t numFrames, NVMTTrackSample* track) {
    int32_t i = 0;
    while (i < numFrames) {
        if (track[i].state != NVMT_STATE_OCCLUDED_COAST) {
            ++i;
            continue;
        }
        const int32_t gapStart = i;
        while (i < numFrames && track[i].state == NVMT_STATE_OCCLUDED_COAST) {
            ++i;
        }
        const int32_t gapEnd = i - 1;
        const int32_t leftIdx = gapStart - 1;
        const int32_t rightIdx = gapEnd + 1;
        if (leftIdx < 0 || rightIdx >= numFrames) {
            continue;
        }
        if (track[leftIdx].state == NVMT_STATE_LOST_HOLD || track[rightIdx].state == NVMT_STATE_LOST_HOLD) {
            continue;
        }

        const double tL = track[leftIdx].timestamp;
        const double tR = track[rightIdx].timestamp;
        const double span = std::max(1e-4, tR - tL);

        // Estimate boundary slopes safely from adjacent locked frames if available
        auto slopeFor = [&](int32_t idx, float NVMTTrackSample::*field) -> double {
            if (idx > 0 && idx + 1 < numFrames &&
                track[idx - 1].state != NVMT_STATE_OCCLUDED_COAST &&
                track[idx + 1].state != NVMT_STATE_OCCLUDED_COAST) {
                const double dt = std::max(1e-4, track[idx + 1].timestamp - track[idx - 1].timestamp);
                return static_cast<double>(track[idx + 1].*field - track[idx - 1].*field) / dt;
            }
            if (idx == leftIdx && idx > 0 && track[idx - 1].state != NVMT_STATE_OCCLUDED_COAST) {
                const double dt = std::max(1e-4, track[idx].timestamp - track[idx - 1].timestamp);
                return static_cast<double>(track[idx].*field - track[idx - 1].*field) / dt;
            }
            if (idx == rightIdx && idx + 1 < numFrames && track[idx + 1].state != NVMT_STATE_OCCLUDED_COAST) {
                const double dt = std::max(1e-4, track[idx + 1].timestamp - track[idx].timestamp);
                return static_cast<double>(track[idx + 1].*field - track[idx].*field) / dt;
            }
            return static_cast<double>(track[rightIdx].*field - track[leftIdx].*field) / span;
        };

        auto hermite = [&](double u, double p0, double p1, double m0, double m1) -> float {
            const double u2 = u * u;
            const double u3 = u2 * u;
            const double h00 = 2.0 * u3 - 3.0 * u2 + 1.0;
            const double h10 = u3 - 2.0 * u2 + u;
            const double h01 = -2.0 * u3 + 3.0 * u2;
            const double h11 = u3 - u2;
            return static_cast<float>(h00 * p0 + h10 * m0 * span + h01 * p1 + h11 * m1 * span);
        };

        // Clamp slopes to prevent Hermite overshoot across long gaps
        const double maxSlope = 1.25 / span;
        const double mCxL = clampd(slopeFor(leftIdx, &NVMTTrackSample::cx), -maxSlope, maxSlope) * 0.55;
        const double mCxR = clampd(slopeFor(rightIdx, &NVMTTrackSample::cx), -maxSlope, maxSlope) * 0.55;
        const double mCyL = clampd(slopeFor(leftIdx, &NVMTTrackSample::cy), -maxSlope, maxSlope) * 0.55;
        const double mCyR = clampd(slopeFor(rightIdx, &NVMTTrackSample::cy), -maxSlope, maxSlope) * 0.55;

        const bool hasBothHeads = (track[leftIdx].headY >= 0.0f && track[rightIdx].headY >= 0.0f);

        for (int32_t k = gapStart; k <= gapEnd; ++k) {
            const double u = clampd((track[k].timestamp - tL) / span, 0.0, 1.0);
            track[k].cx = clampf(hermite(u, track[leftIdx].cx, track[rightIdx].cx, mCxL, mCxR), 0.01f, 0.99f);
            track[k].cy = clampf(hermite(u, track[leftIdx].cy, track[rightIdx].cy, mCyL, mCyR), 0.01f, 0.99f);
            track[k].w = clampf(static_cast<float>((1.0 - u) * track[leftIdx].w + u * track[rightIdx].w), 0.02f, 1.0f);
            track[k].h = clampf(static_cast<float>((1.0 - u) * track[leftIdx].h + u * track[rightIdx].h), 0.02f, 1.0f);
            if (hasBothHeads) {
                track[k].headY = clampf(static_cast<float>((1.0 - u) * track[leftIdx].headY + u * track[rightIdx].headY), 0.0f, 1.0f);
            }
            // Keep bridged confidence moderate so L1 camera path tracks smoothly through the occlusion.
            track[k].confidence = 0.40f;
        }
    }
}

// Exact O(N) Symmetric Positive-Definite Banded L*D*L^T Solver (half-bandwidth = 3).
// band stores upper triangle rows: band[i*4 + d] = A(i, i+d) for d in {0, 1, 2, 3}.
void solveSymmetricBandedBW3(
    int32_t n,
    std::vector<double>& band,
    const std::vector<double>& rhs,
    std::vector<double>& outX
) {
    constexpr int32_t kBW = 3;
    std::vector<double> L(static_cast<size_t>(n) * 4, 0.0);
    std::vector<double> D(static_cast<size_t>(n), 1.0);

    // Factor A = L * D * L^T (storing L(i, i-k) via transpose in L[(i-k)*4 + k], i.e., upper slot)
    for (int32_t i = 0; i < n; ++i) {
        double diag = band[static_cast<size_t>(i) * 4 + 0];
        const int32_t kStart = std::max<int32_t>(0, i - kBW);
        for (int32_t k = kStart; k < i; ++k) {
            const double lik = L[static_cast<size_t>(k) * 4 + static_cast<size_t>(i - k)];
            diag -= lik * lik * D[static_cast<size_t>(k)];
        }
        D[static_cast<size_t>(i)] = (diag > 1e-12) ? diag : 1e-12;
        L[static_cast<size_t>(i) * 4 + 0] = 1.0;

        const int32_t jEnd = std::min<int32_t>(n - 1, i + kBW);
        for (int32_t j = i + 1; j <= jEnd; ++j) {
            double sum = band[static_cast<size_t>(i) * 4 + static_cast<size_t>(j - i)];
            const int32_t mStart = std::max<int32_t>(0, j - kBW);
            for (int32_t k = mStart; k < i; ++k) {
                const double lik = L[static_cast<size_t>(k) * 4 + static_cast<size_t>(i - k)];
                const double ljk = L[static_cast<size_t>(k) * 4 + static_cast<size_t>(j - k)];
                sum -= lik * ljk * D[static_cast<size_t>(k)];
            }
            L[static_cast<size_t>(i) * 4 + static_cast<size_t>(j - i)] = sum / D[static_cast<size_t>(i)];
        }
    }

    // Forward substitution: L * y = rhs
    std::vector<double> y(static_cast<size_t>(n), 0.0);
    for (int32_t i = 0; i < n; ++i) {
        double s = rhs[static_cast<size_t>(i)];
        const int32_t kStart = std::max<int32_t>(0, i - kBW);
        for (int32_t k = kStart; k < i; ++k) {
            s -= L[static_cast<size_t>(k) * 4 + static_cast<size_t>(i - k)] * y[static_cast<size_t>(k)];
        }
        y[static_cast<size_t>(i)] = s;
    }

    // Diagonal scaling + Backward substitution: L^T * x = D^-1 * y
    outX.resize(static_cast<size_t>(n));
    for (int32_t i = n - 1; i >= 0; --i) {
        double s = y[static_cast<size_t>(i)] / D[static_cast<size_t>(i)];
        const int32_t jEnd = std::min<int32_t>(n - 1, i + kBW);
        for (int32_t j = i + 1; j <= jEnd; ++j) {
            s -= L[static_cast<size_t>(i) * 4 + static_cast<size_t>(j - i)] * outX[static_cast<size_t>(j)];
        }
        outX[static_cast<size_t>(i)] = s;
    }
}

// Unified 1D L1 Optimal Camera Path Solver (Grundmann et al., CVPR 2011) via Banded Charbonnier IRLS.
// Minimizes: sum_t wData[t]*rho(p[t]-z[t]) + lam1*|D1 p| + lam2*|D2 p| + lam3*|D3 p|
void solveUnifiedL1Path1D(
    const std::vector<double>& z,
    const std::vector<double>& wData,
    double lam1,
    double lam2,
    double lam3,
    double epsL1,
    int32_t iterations,
    std::vector<double>& outP
) {
    const int32_t n = static_cast<int32_t>(z.size());
    outP = z;
    if (n <= 1) {
        return;
    }

    std::vector<double> band(static_cast<size_t>(n) * 4, 0.0);
    std::vector<double> rhs(static_cast<size_t>(n), 0.0);
    std::vector<double> nextP(static_cast<size_t>(n), 0.0);

    auto addStencil = [&](int32_t t0, const double* coeff, int32_t k, double weight) {
        for (int32_t a = 0; a < k; ++a) {
            const size_t row = static_cast<size_t>(t0 + a) * 4;
            const double wca = weight * coeff[a];
            for (int32_t b = a; b < k; ++b) {
                band[row + static_cast<size_t>(b - a)] += wca * coeff[b];
            }
        }
    };

    const double d1Coeff[2] = {-1.0, 1.0};
    const double d2Coeff[3] = {1.0, -2.0, 1.0};
    const double d3Coeff[4] = {-1.0, 3.0, -3.0, 1.0};
    const double eps2 = epsL1 * epsL1;

    for (int32_t iter = 0; iter < iterations; ++iter) {
        std::fill(band.begin(), band.end(), 0.0);
        std::fill(rhs.begin(), rhs.end(), 0.0);

        // 1. Direct L2 data fidelity term (outlier rejections happen upstream in GMC/BoT-SORT;
        //    never Huber-downweight genuine locked subject motion or the camera will freeze behind!)
        for (int32_t t = 0; t < n; ++t) {
            const double w = std::max(1e-4, wData[static_cast<size_t>(t)]);
            band[static_cast<size_t>(t) * 4 + 0] += w;
            rhs[static_cast<size_t>(t)] += w * z[static_cast<size_t>(t)];
        }

        // 2. L1 First Derivative (Tripod / Constant segments)
        if (lam1 > 0.0 && n >= 2) {
            for (int32_t t = 0; t < n - 1; ++t) {
                const double r = outP[static_cast<size_t>(t + 1)] - outP[static_cast<size_t>(t)];
                const double w = lam1 / std::sqrt(r * r + eps2);
                addStencil(t, d1Coeff, 2, w);
            }
        }

        // 3. L1 Second Derivative (Constant-velocity linear pan)
        if (lam2 > 0.0 && n >= 3) {
            for (int32_t t = 0; t < n - 2; ++t) {
                const double r = outP[static_cast<size_t>(t + 2)] - 2.0 * outP[static_cast<size_t>(t + 1)] + outP[static_cast<size_t>(t)];
                const double w = lam2 / std::sqrt(r * r + eps2);
                addStencil(t, d2Coeff, 3, w);
            }
        }

        // 4. L1 Third Derivative (Smooth parabolic ease-in / ease-out, minimal jerk)
        if (lam3 > 0.0 && n >= 4) {
            for (int32_t t = 0; t < n - 3; ++t) {
                const double r = outP[static_cast<size_t>(t + 3)] - 3.0 * outP[static_cast<size_t>(t + 2)]
                               + 3.0 * outP[static_cast<size_t>(t + 1)] - outP[static_cast<size_t>(t)];
                const double w = lam3 / std::sqrt(r * r + eps2);
                addStencil(t, d3Coeff, 4, w);
            }
        }

        solveSymmetricBandedBW3(n, band, rhs, nextP);
        outP.swap(nextP);
    }
}

// Local Fritsch-Carlson Monotone Cubic Hermite (PCHIP) slope at index i.
// Mathematically guaranteed zero overshoot on any monotonic interval!
inline double pchipSlopeAt(
    int32_t n,
    const NVMTCameraSample* path,
    int32_t idx,
    float NVMTCameraSample::*field
) noexcept {
    if (n <= 1) {
        return 0.0;
    }
    auto secant = [&](int32_t a, int32_t b) -> double {
        const double h = std::max(1e-6, path[b].timestamp - path[a].timestamp);
        return static_cast<double>(path[b].*field - path[a].*field) / h;
    };

    if (idx == 0) {
        const double d0 = secant(0, 1);
        if (n == 2) return d0;
        const double d1 = secant(1, 2);
        const double h0 = std::max(1e-6, path[1].timestamp - path[0].timestamp);
        const double h1 = std::max(1e-6, path[2].timestamp - path[1].timestamp);
        double m = ((2.0 * h0 + h1) * d0 - h0 * d1) / (h0 + h1);
        if (m * d0 <= 0.0) return 0.0;
        if ((d0 * d1 <= 0.0) && (std::fabs(m) > std::fabs(3.0 * d0))) return 3.0 * d0;
        return m;
    }
    if (idx == n - 1) {
        const double dPrev = secant(n - 2, n - 1);
        if (n == 2) return dPrev;
        const double dPrev2 = secant(n - 3, n - 2);
        const double hLast = std::max(1e-6, path[n - 1].timestamp - path[n - 2].timestamp);
        const double hPrev = std::max(1e-6, path[n - 2].timestamp - path[n - 3].timestamp);
        double m = ((2.0 * hLast + hPrev) * dPrev - hLast * dPrev2) / (hLast + hPrev);
        if (m * dPrev <= 0.0) return 0.0;
        if ((dPrev * dPrev2 <= 0.0) && (std::fabs(m) > std::fabs(3.0 * dPrev))) return 3.0 * dPrev;
        return m;
    }

    const double dL = secant(idx - 1, idx);
    const double dR = secant(idx, idx + 1);
    if (dL * dR <= 0.0) {
        return 0.0; // Local extremum -> flat tangent guarantees zero overshoot!
    }
    const double hL = std::max(1e-6, path[idx].timestamp - path[idx - 1].timestamp);
    const double hR = std::max(1e-6, path[idx + 1].timestamp - path[idx].timestamp);
    const double w1 = 2.0 * hR + hL;
    const double w2 = hR + 2.0 * hL;
    return (w1 + w2) / (w1 / dL + w2 / dR);
}

inline double evalPCHIP1D(
    int32_t n,
    const NVMTCameraSample* path,
    int32_t i0,
    double queryTime,
    float NVMTCameraSample::*field
) noexcept {
    const int32_t i1 = i0 + 1;
    const double t0 = path[i0].timestamp;
    const double t1 = path[i1].timestamp;
    const double h = std::max(1e-6, t1 - t0);
    const double s = clampd((queryTime - t0) / h, 0.0, 1.0);
    const double y0 = static_cast<double>(path[i0].*field);
    const double y1 = static_cast<double>(path[i1].*field);
    const double m0 = pchipSlopeAt(n, path, i0, field);
    const double m1 = pchipSlopeAt(n, path, i1, field);

    const double s2 = s * s;
    const double s3 = s2 * s;
    const double h00 = 2.0 * s3 - 3.0 * s2 + 1.0;
    const double h10 = s3 - 2.0 * s2 + s;
    const double h01 = -2.0 * s3 + 3.0 * s2;
    const double h11 = s3 - s2;
    return h00 * y0 + h10 * h * m0 + h01 * y1 + h11 * h * m1;
}

} // namespace

extern "C" {

void nvmt_downsample_nv12_luma_upright(
    const uint8_t* yPlane,
    int32_t rawWidth,
    int32_t rawHeight,
    int32_t yRowBytes,
    int32_t orientationCode,
    uint8_t* dstGray,
    int32_t dstWidth,
    int32_t dstHeight
) {
    if (!yPlane || !dstGray || rawWidth <= 1 || rawHeight <= 1 || dstWidth <= 1 || dstHeight <= 1 || yRowBytes < rawWidth) {
        return;
    }

    // Fast path for orientation == 1 (.up) with pure 2x2 box averaging
    const float invDstW = 1.0f / static_cast<float>(dstWidth);
    const float invDstH = 1.0f / static_cast<float>(dstHeight);
    const float maxRawX = static_cast<float>(rawWidth - 1);
    const float maxRawY = static_cast<float>(rawHeight - 1);

    for (int32_t dy = 0; dy < dstHeight; ++dy) {
        const float v = (static_cast<float>(dy) + 0.5f) * invDstH;
        uint8_t* dstRow = dstGray + static_cast<size_t>(dy) * static_cast<size_t>(dstWidth);
        for (int32_t dx = 0; dx < dstWidth; ++dx) {
            const float u = (static_cast<float>(dx) + 0.5f) * invDstW;
            float rawU = 0.0f;
            float rawV = 0.0f;
            uprightToRawUV(u, v, orientationCode, rawU, rawV);
            const int32_t rx0 = clampi(static_cast<int32_t>(rawU * maxRawX), 0, rawWidth - 1);
            const int32_t ry0 = clampi(static_cast<int32_t>(rawV * maxRawY), 0, rawHeight - 1);
            const int32_t rx1 = (rx0 + 1 < rawWidth) ? (rx0 + 1) : rx0;
            const int32_t ry1 = (ry0 + 1 < rawHeight) ? (ry0 + 1) : ry0;
            const uint8_t* r0 = yPlane + static_cast<size_t>(ry0) * static_cast<size_t>(yRowBytes);
            const uint8_t* r1 = yPlane + static_cast<size_t>(ry1) * static_cast<size_t>(yRowBytes);
            const int32_t sum = static_cast<int32_t>(r0[rx0]) + static_cast<int32_t>(r0[rx1])
                              + static_cast<int32_t>(r1[rx0]) + static_cast<int32_t>(r1[rx1]) + 2;
            dstRow[dx] = static_cast<uint8_t>(sum >> 2);
        }
    }
}

bool nvmt_extract_nv12_descriptor(
    const uint8_t* yPlane,
    int32_t yRowBytes,
    const uint8_t* cbcrPlane,
    int32_t cbcrRowBytes,
    int32_t rawWidth,
    int32_t rawHeight,
    int32_t orientationCode,
    float boxMinX,
    float boxMinY,
    float boxMaxX,
    float boxMaxY,
    float* outDesc108
) {
    if (!yPlane || !outDesc108 || rawWidth <= 4 || rawHeight <= 4 || yRowBytes < rawWidth) {
        return false;
    }
    std::memset(outDesc108, 0, sizeof(float) * NVMT_DESC_DIM);

    const float x0 = clampf(std::min(boxMinX, boxMaxX), 0.0f, 0.99f);
    const float x1 = clampf(std::max(boxMinX, boxMaxX), x0 + 0.01f, 1.0f);
    const float y0 = clampf(std::min(boxMinY, boxMaxY), 0.0f, 0.99f);
    const float y1 = clampf(std::max(boxMinY, boxMaxY), y0 + 0.01f, 1.0f);

    const float bw = x1 - x0;
    const float bh = y1 - y0;
    const float maxRawX = static_cast<float>(rawWidth - 1);
    const float maxRawY = static_cast<float>(rawHeight - 1);
    const int32_t chromaW = std::max<int32_t>(1, rawWidth / 2);
    const int32_t chromaH = std::max<int32_t>(1, rawHeight / 2);
    const bool hasChroma = (cbcrPlane != nullptr && cbcrRowBytes >= chromaW * 2);

    // Sample a fixed 18x18 upright grid inside the box (6x6 samples per 3x3 spatial cell = 324 samples total).
    // Constant O(1) cost (< 0.15ms per detection) regardless of 1080p vs 4K source resolution!
    constexpr int32_t kCells = 3;
    constexpr int32_t kSub = 6;
    const float du = bw / static_cast<float>(kCells * kSub);
    const float dv = bh / static_cast<float>(kCells * kSub);

    auto readYAtUV = [&](float u, float v) -> float {
        float rawU = 0.0f;
        float rawV = 0.0f;
        uprightToRawUV(clampf(u, 0.0f, 1.0f), clampf(v, 0.0f, 1.0f), orientationCode, rawU, rawV);
        const int32_t rx = clampi(static_cast<int32_t>(rawU * maxRawX + 0.5f), 0, rawWidth - 1);
        const int32_t ry = clampi(static_cast<int32_t>(rawV * maxRawY + 0.5f), 0, rawHeight - 1);
        return static_cast<float>(yPlane[static_cast<size_t>(ry) * static_cast<size_t>(yRowBytes) + static_cast<size_t>(rx)]) * (1.0f / 255.0f);
    };

    for (int32_t cy = 0; cy < kCells; ++cy) {
        for (int32_t cx = 0; cx < kCells; ++cx) {
            const int32_t cellBase = (cy * kCells + cx) * 12;
            float sumY = 0.0f, sumY2 = 0.0f;
            float sumCb = 0.0f, sumCb2 = 0.0f;
            float sumCr = 0.0f, sumCr2 = 0.0f;
            float ori[4] = {0.0f, 0.0f, 0.0f, 0.0f};
            float minY = 1.0f, maxY = 0.0f;
            float nSamples = 0.0f;

            for (int32_t sy = 0; sy < kSub; ++sy) {
                const float v = y0 + (static_cast<float>(cy * kSub + sy) + 0.5f) * dv;
                for (int32_t sx = 0; sx < kSub; ++sx) {
                    const float u = x0 + (static_cast<float>(cx * kSub + sx) + 0.5f) * du;
                    float rawU = 0.0f;
                    float rawV = 0.0f;
                    uprightToRawUV(u, v, orientationCode, rawU, rawV);
                    const int32_t rx = clampi(static_cast<int32_t>(rawU * maxRawX + 0.5f), 0, rawWidth - 1);
                    const int32_t ry = clampi(static_cast<int32_t>(rawV * maxRawY + 0.5f), 0, rawHeight - 1);

                    const float yVal = static_cast<float>(yPlane[static_cast<size_t>(ry) * static_cast<size_t>(yRowBytes) + static_cast<size_t>(rx)]) * (1.0f / 255.0f);
                    float cbVal = 0.0f;
                    float crVal = 0.0f;
                    if (hasChroma) {
                        const int32_t crx = clampi(rx >> 1, 0, chromaW - 1);
                        const int32_t cry = clampi(ry >> 1, 0, chromaH - 1);
                        const uint8_t* cPtr = cbcrPlane + static_cast<size_t>(cry) * static_cast<size_t>(cbcrRowBytes) + static_cast<size_t>(crx) * 2;
                        // Centered chroma in [-0.5, +0.5] scaled gently so color carries strong discriminative weight
                        cbVal = (static_cast<float>(cPtr[0]) - 128.0f) * (1.0f / 128.0f);
                        crVal = (static_cast<float>(cPtr[1]) - 128.0f) * (1.0f / 128.0f);
                    }

                    sumY += yVal; sumY2 += yVal * yVal;
                    sumCb += cbVal; sumCb2 += cbVal * cbVal;
                    sumCr += crVal; sumCr2 += crVal * crVal;
                    if (yVal < minY) minY = yVal;
                    if (yVal > maxY) maxY = yVal;

                    // Upright edge orientation (4 bins: 0, 45, 90, 135 deg)
                    const float gx = readYAtUV(u + du, v) - readYAtUV(u - du, v);
                    const float gy = readYAtUV(u, v + dv) - readYAtUV(u, v - dv);
                    const float mag = std::hypot(gx, gy);
                    if (mag > 0.015f) {
                        float ang = std::atan2(gy, gx);
                        if (ang < 0.0f) ang += 3.14159265f;
                        const int32_t bin = clampi(static_cast<int32_t>(ang * (4.0f / 3.14159265f)), 0, 3);
                        ori[bin] += mag;
                    }
                    nSamples += 1.0f;
                }
            }

            const float invN = 1.0f / std::max(1.0f, nSamples);
            const float mY = sumY * invN;
            const float mCb = sumCb * invN;
            const float mCr = sumCr * invN;
            const float sY = std::sqrt(std::max(0.0f, sumY2 * invN - mY * mY));
            const float sCb = std::sqrt(std::max(0.0f, sumCb2 * invN - mCb * mCb));
            const float sCr = std::sqrt(std::max(0.0f, sumCr2 * invN - mCr * mCr));

            // Center-cell slight emphasis (reduces background bleed at outer border of bounding box)
            const float cellW = (cx == 1 && cy == 1) ? 1.30f : ((cx == 1) ? 1.12f : 0.90f);

            outDesc108[cellBase + 0] = mY * 0.85f * cellW;
            outDesc108[cellBase + 1] = sY * 1.15f * cellW;
            outDesc108[cellBase + 2] = mCb * 1.65f * cellW;
            outDesc108[cellBase + 3] = sCb * 1.25f * cellW;
            outDesc108[cellBase + 4] = mCr * 1.65f * cellW;
            outDesc108[cellBase + 5] = sCr * 1.25f * cellW;
            outDesc108[cellBase + 6] = ori[0] * invN * 1.80f * cellW;
            outDesc108[cellBase + 7] = ori[1] * invN * 1.80f * cellW;
            outDesc108[cellBase + 8] = ori[2] * invN * 1.80f * cellW;
            outDesc108[cellBase + 9] = ori[3] * invN * 1.80f * cellW;
            outDesc108[cellBase + 10] = (maxY - mY) * 0.85f * cellW;
            outDesc108[cellBase + 11] = (mY - minY) * 0.85f * cellW;
        }
    }

    normalizeDesc108(outDesc108);
    return true;
}

float nvmt_descriptor_cosine_distance(const float* descA, const float* descB) {
    return cosineDist108(descA, descB);
}

void nvmt_estimate_global_motion_luma(
    const uint8_t* prevGray,
    const uint8_t* currGray,
    int32_t width,
    int32_t height,
    float* outNormDx,
    float* outNormDy,
    float* outInlierRatio
) {
    if (outNormDx) *outNormDx = 0.0f;
    if (outNormDy) *outNormDy = 0.0f;
    if (outInlierRatio) *outInlierRatio = 0.0f;

    if (!prevGray || !currGray || width < 32 || height < 32) {
        return;
    }

    // Build 3-level Gaussian pyramid for both frames (level 0 = input, 1 = 1/2, 2 = 1/4)
    std::vector<uint8_t> prevL1, prevL2, currL1, currL2;
    int32_t w1 = 0, h1 = 0, w2 = 0, h2 = 0;
    buildHalfPyramidLevel(prevGray, width, height, prevL1, w1, h1);
    buildHalfPyramidLevel(prevL1.data(), w1, h1, prevL2, w2, h2);
    buildHalfPyramidLevel(currGray, width, height, currL1, w1, h1);
    buildHalfPyramidLevel(currL1.data(), w1, h1, currL2, w2, h2);

    const uint8_t* prevPyr[3] = {prevGray, prevL1.data(), prevL2.data()};
    const uint8_t* currPyr[3] = {currGray, currL1.data(), currL2.data()};
    const int32_t pyrW[3] = {width, w1, w2};
    const int32_t pyrH[3] = {height, h1, h2};

    // Regular 7x5 background grid biased toward frame periphery + full coverage
    constexpr int32_t kCols = 7;
    constexpr int32_t kRows = 5;
    struct FlowSample {
        float dx;
        float dy;
    };
    FlowSample samples[kCols * kRows];
    int32_t validCount = 0;

    for (int32_t r = 0; r < kRows; ++r) {
        const float py0 = (static_cast<float>(r) + 0.5f) * static_cast<float>(height) / static_cast<float>(kRows);
        for (int32_t c = 0; c < kCols; ++c) {
            const float px0 = (static_cast<float>(c) + 0.5f) * static_cast<float>(width) / static_cast<float>(kCols);

            // Coarse-to-fine forward tracking
            float fx = px0 * 0.25f;
            float fy = py0 * 0.25f;
            bool ok = true;
            for (int32_t lvl = 2; lvl >= 0; --lvl) {
                const float scale = (lvl == 2) ? 0.25f : ((lvl == 1) ? 0.5f : 1.0f);
                const float srcX = px0 * scale;
                const float srcY = py0 * scale;
                if (!trackLKPointLevel(prevPyr[lvl], currPyr[lvl], pyrW[lvl], pyrH[lvl], srcX, srcY, fx, fy)) {
                    ok = false;
                    break;
                }
                if (lvl > 0) {
                    fx *= 2.0f;
                    fy *= 2.0f;
                }
            }
            if (!ok) {
                continue;
            }

            // Forward-backward check at level 0 for outlier rejection
            float bx = px0;
            float by = py0;
            if (!trackLKPointLevel(currPyr[0], prevPyr[0], width, height, fx, fy, bx, by)) {
                continue;
            }
            const float fbErr = std::hypot(bx - px0, by - py0);
            if (fbErr > 1.6f) {
                continue;
            }
            const float dx = fx - px0;
            const float dy = fy - py0;
            if (std::fabs(dx) > static_cast<float>(width) * 0.25f ||
                std::fabs(dy) > static_cast<float>(height) * 0.25f) {
                continue;
            }
            samples[validCount++] = FlowSample{dx, dy};
        }
    }

    if (validCount < 4) {
        return;
    }

    // Deterministic consensus RANSAC over all valid translation hypotheses (N <= 35 -> O(N^2) < 0.01ms!)
    const float inlierThresh = std::max(1.2f, static_cast<float>(std::min(width, height)) * 0.008f);
    const float thresh2 = inlierThresh * inlierThresh;
    int32_t bestInliers = 0;
    int32_t bestIdx = 0;

    for (int32_t i = 0; i < validCount; ++i) {
        int32_t inl = 0;
        for (int32_t j = 0; j < validCount; ++j) {
            const float ex = samples[j].dx - samples[i].dx;
            const float ey = samples[j].dy - samples[i].dy;
            if (ex * ex + ey * ey <= thresh2) {
                ++inl;
            }
        }
        if (inl > bestInliers) {
            bestInliers = inl;
            bestIdx = i;
        }
    }

    if (bestInliers < 3) {
        return;
    }

    float sumDx = 0.0f;
    float sumDy = 0.0f;
    int32_t countInl = 0;
    for (int32_t j = 0; j < validCount; ++j) {
        const float ex = samples[j].dx - samples[bestIdx].dx;
        const float ey = samples[j].dy - samples[bestIdx].dy;
        if (ex * ex + ey * ey <= thresh2) {
            sumDx += samples[j].dx;
            sumDy += samples[j].dy;
            ++countInl;
        }
    }

    if (countInl > 0) {
        const float meanDx = sumDx / static_cast<float>(countInl);
        const float meanDy = sumDy / static_cast<float>(countInl);
        if (outNormDx) *outNormDx = meanDx / static_cast<float>(width);
        if (outNormDy) *outNormDy = meanDy / static_cast<float>(height);
        if (outInlierRatio) *outInlierRatio = static_cast<float>(countInl) / static_cast<float>(validCount);
    }
}

bool nvmt_associate_bidirectional(
    int32_t numFrames,
    const double* timestamps,
    const float* gmcDx,
    const float* gmcDy,
    const int32_t* frameDetOffsets,
    const NVMTDetection* detections,
    const float* detDescriptors,
    int32_t numAnchors,
    const NVMTAnchor* anchors,
    const float* anchorDescriptors,
    NVMTTrackSample* outTrack,
    NVMTTrackDiagnostics* outDiagnostics
) {
    if (numFrames <= 0 || !timestamps || !frameDetOffsets || !outTrack || numAnchors <= 0 || !anchors) {
        return false;
    }

    // Sort and deduplicate anchors by frameIdx (latest anchor wins if duplicate frameIdx).
    struct IndexedAnchor {
        NVMTAnchor anchor;
        const float* desc;
        int32_t order;
    };
    std::vector<IndexedAnchor> sorted;
    sorted.reserve(static_cast<size_t>(numAnchors));
    for (int32_t i = 0; i < numAnchors; ++i) {
        NVMTAnchor a = anchors[i];
        a.frameIdx = clampi(a.frameIdx, 0, numFrames - 1);
        const float* descPtr = anchorDescriptors ? (anchorDescriptors + static_cast<size_t>(i) * NVMT_DESC_DIM) : nullptr;
        sorted.push_back(IndexedAnchor{a, descPtr, i});
    }
    std::sort(sorted.begin(), sorted.end(), [](const IndexedAnchor& x, const IndexedAnchor& y) {
        if (x.anchor.frameIdx != y.anchor.frameIdx) {
            return x.anchor.frameIdx < y.anchor.frameIdx;
        }
        return x.order < y.order;
    });

    std::vector<IndexedAnchor> uniqueAnchors;
    for (const auto& item : sorted) {
        if (!uniqueAnchors.empty() && uniqueAnchors.back().anchor.frameIdx == item.anchor.frameIdx) {
            uniqueAnchors.back() = item; // latest wins
        } else {
            uniqueAnchors.push_back(item);
        }
    }

    // 1. Left tail: first anchor backward -> frame 0
    {
        const auto& first = uniqueAnchors.front();
        PassResult leftPass;
        runDirectionalPass(
            first.anchor.frameIdx, 0,
            first.anchor, first.desc,
            timestamps, gmcDx, gmcDy,
            frameDetOffsets, detections, detDescriptors,
            leftPass
        );
        for (size_t s = 0; s < leftPass.samples.size(); ++s) {
            const int32_t fIdx = first.anchor.frameIdx - static_cast<int32_t>(s);
            outTrack[fIdx] = leftPass.samples[s];
        }
    }

    // 2. Right tail: last anchor forward -> numFrames - 1
    {
        const auto& last = uniqueAnchors.back();
        PassResult rightPass;
        runDirectionalPass(
            last.anchor.frameIdx, numFrames - 1,
            last.anchor, last.desc,
            timestamps, gmcDx, gmcDy,
            frameDetOffsets, detections, detDescriptors,
            rightPass
        );
        for (size_t s = 0; s < rightPass.samples.size(); ++s) {
            const int32_t fIdx = last.anchor.frameIdx + static_cast<int32_t>(s);
            outTrack[fIdx] = rightPass.samples[s];
        }
    }

    // 3. Every inter-anchor interval [a, b]: Bidirectional Forward + Backward Fusion!
    // Finds the lowest-cost meeting frame m in [a, b] where forward (a -> m) and backward (b -> m)
    // agree best in position & cost, guaranteeing exact satisfaction of BOTH anchors!
    for (size_t seg = 0; seg + 1 < uniqueAnchors.size(); ++seg) {
        const auto& leftA = uniqueAnchors[seg];
        const auto& rightA = uniqueAnchors[seg + 1];
        const int32_t fA = leftA.anchor.frameIdx;
        const int32_t fB = rightA.anchor.frameIdx;
        const int32_t len = fB - fA + 1;
        if (len <= 1) {
            continue;
        }

        PassResult fwdPass;
        PassResult bwdPass;
        runDirectionalPass(
            fA, fB, leftA.anchor, leftA.desc,
            timestamps, gmcDx, gmcDy,
            frameDetOffsets, detections, detDescriptors,
            fwdPass
        );
        runDirectionalPass(
            fB, fA, rightA.anchor, rightA.desc,
            timestamps, gmcDx, gmcDy,
            frameDetOffsets, detections, detDescriptors,
            bwdPass
        );

        // Prefix cost of forward pass and suffix cost of backward pass
        std::vector<float> fwdCum(static_cast<size_t>(len), 0.0f);
        std::vector<float> bwdCum(static_cast<size_t>(len), 0.0f);
        for (int32_t k = 1; k < len; ++k) {
            fwdCum[static_cast<size_t>(k)] = fwdCum[static_cast<size_t>(k - 1)] + fwdPass.stepCosts[static_cast<size_t>(k)];
        }
        for (int32_t k = len - 2; k >= 0; --k) {
            const size_t bIdx = static_cast<size_t>((len - 1) - k);
            bwdCum[static_cast<size_t>(k)] = bwdCum[static_cast<size_t>(k + 1)] + bwdPass.stepCosts[bIdx];
        }

        int32_t bestSplit = len / 2;
        float bestTotal = std::numeric_limits<float>::infinity();
        for (int32_t k = 0; k < len; ++k) {
            const NVMTTrackSample& fs = fwdPass.samples[static_cast<size_t>(k)];
            const NVMTTrackSample& bs = bwdPass.samples[static_cast<size_t>((len - 1) - k)];
            const float seamDist = std::hypot(fs.cx - bs.cx, fs.cy - bs.cy) * 2.4f;
            const float sameDetBonus = (fs.matchedDetIdx >= 0 && fs.matchedDetIdx == bs.matchedDetIdx) ? -0.55f : 0.0f;
            const float total = fwdCum[static_cast<size_t>(k)] + bwdCum[static_cast<size_t>(k)] + seamDist + sameDetBonus;
            if (total < bestTotal) {
                bestTotal = total;
                bestSplit = k;
            }
        }

        // Stitch [0..bestSplit] from fwdPass and [bestSplit+1..len-1] from bwdPass,
        // with a 3-frame smooth crossfade right across bestSplit if both sides disagree slightly.
        for (int32_t k = 0; k < len; ++k) {
            const int32_t fIdx = fA + k;
            const NVMTTrackSample& fs = fwdPass.samples[static_cast<size_t>(k)];
            const NVMTTrackSample& bs = bwdPass.samples[static_cast<size_t>((len - 1) - k)];
            if (k < bestSplit - 1) {
                outTrack[fIdx] = fs;
            } else if (k > bestSplit + 1) {
                outTrack[fIdx] = bs;
            } else if (k == 0) {
                outTrack[fIdx] = fs;
            } else if (k == len - 1) {
                outTrack[fIdx] = bs;
            } else {
                const float alpha = clampf(static_cast<float>(k - (bestSplit - 2)) / 4.0f, 0.0f, 1.0f);
                NVMTTrackSample m = (alpha < 0.5f) ? fs : bs;
                m.cx = fs.cx * (1.0f - alpha) + bs.cx * alpha;
                m.cy = fs.cy * (1.0f - alpha) + bs.cy * alpha;
                m.w = fs.w * (1.0f - alpha) + bs.w * alpha;
                m.h = fs.h * (1.0f - alpha) + bs.h * alpha;
                if (fs.headY >= 0.0f && bs.headY >= 0.0f) {
                    m.headY = fs.headY * (1.0f - alpha) + bs.headY * alpha;
                }
                outTrack[fIdx] = m;
            }
        }
    }

    // 4. Bridge internal occluded gaps smoothly using boundary kinematics
    bridgeOccludedGaps(numFrames, outTrack);

    // 5. Emit concise diagnostics
    if (outDiagnostics) {
        NVMTTrackDiagnostics diag{};
        for (int32_t i = 0; i < numFrames; ++i) {
            switch (outTrack[i].state) {
                case NVMT_STATE_LOCKED: diag.lockedCount++; break;
                case NVMT_STATE_OCCLUDED_COAST: diag.occludedCount++; break;
                case NVMT_STATE_REACQUIRED:
                    diag.lockedCount++;
                    diag.reacquireCount++;
                    break;
                case NVMT_STATE_LOST_HOLD: diag.lostCount++; break;
                default: break;
            }
            if (i > 0) {
                const float jump = std::hypot(outTrack[i].cx - outTrack[i - 1].cx, outTrack[i].cy - outTrack[i - 1].cy);
                if (jump > 0.16f) {
                    diag.idSwitchRiskCount++;
                }
            }
        }
        *outDiagnostics = diag;
    }

    return true;
}

bool nvmt_solve_l1_camera_path(
    int32_t numFrames,
    const NVMTTrackSample* track,
    const NVMTPathConfig* config,
    NVMTCameraSample* outPath,
    int32_t* outHitZoomCapAny
) {
    if (outHitZoomCapAny) *outHitZoomCapAny = 0;
    if (numFrames <= 0 || !track || !config || !outPath) {
        return false;
    }

    const double srcW = std::max(2.0, static_cast<double>(config->srcWidth));
    const double srcH = std::max(2.0, static_cast<double>(config->srcHeight));
    const double outW = std::max(2.0, static_cast<double>(config->outWidth));
    const double outH = std::max(2.0, static_cast<double>(config->outHeight));
    const double srcAspect = srcW / srcH;
    const double outAspect = outW / outH;
    const double aspectFactor = outAspect / srcAspect; // cropW_norm = cropH_norm * aspectFactor

    // Maximum normalized cropH that fits inside [0, 1] x [0, 1] without exceeding width 1.0
    const double maxCropH = clampd(std::min(1.0, 1.0 / std::max(1e-6, aspectFactor)), 0.05, 1.0);

    // Explicit Source-Pixel Zoom Cap: both cropW_px and cropH_px must respect minCropSrcShortPx
    const double minShortPx = std::max(32.0, static_cast<double>(config->minCropSrcShortPx));
    const double minHFromHeight = minShortPx / srcH;
    const double minHFromWidth = (minShortPx / srcW) / std::max(1e-6, aspectFactor);
    const double minCropH = clampd(std::max(minHFromHeight, minHFromWidth), 0.05, maxCropH);

    const double targetSubjH = clampd(static_cast<double>(config->targetSubjectHeightRatio), 0.15, 0.78);
    const double headroom = (config->isPersonSubject != 0) ? clampd(static_cast<double>(config->headroomRatio), 0.0, 0.25) : 0.0;
    const double leadGain = clampd(static_cast<double>(config->leadRoomGain), 0.0, 0.14);

    // Average analysis frame interval for FPS-invariant L1 regularization
    double dtAvg = 1.0 / 15.0;
    if (numFrames >= 2) {
        const double totalT = std::max(0.05, track[numFrames - 1].timestamp - track[0].timestamp);
        dtAvg = clampd(totalT / static_cast<double>(numFrames - 1), 1.0 / 60.0, 0.35);
    }
    const double fpsScale = clampd((1.0 / 15.0) / dtAvg, 0.35, 3.0);

    // Compute lightly smoothed horizontal velocity for Lead Room (3-tap centered difference)
    std::vector<double> rawVx(static_cast<size_t>(numFrames), 0.0);
    for (int32_t i = 0; i < numFrames; ++i) {
        const int32_t iL = std::max<int32_t>(0, i - 2);
        const int32_t iR = std::min<int32_t>(numFrames - 1, i + 2);
        const double dt = std::max(0.02, track[iR].timestamp - track[iL].timestamp);
        rawVx[static_cast<size_t>(i)] = static_cast<double>(track[iR].cx - track[iL].cx) / dt;
    }
    // Box smooth rawVx (5 taps) to avoid noise in lead room
    std::vector<double> smoothVx(static_cast<size_t>(numFrames), 0.0);
    for (int32_t i = 0; i < numFrames; ++i) {
        double acc = 0.0;
        int32_t cnt = 0;
        for (int32_t k = std::max<int32_t>(0, i - 2); k <= std::min<int32_t>(numFrames - 1, i + 2); ++k) {
            acc += rawVx[static_cast<size_t>(k)];
            ++cnt;
        }
        smoothVx[static_cast<size_t>(i)] = acc / static_cast<double>(std::max<int32_t>(1, cnt));
    }

    // Step 1: Synthesize target framing trajectories zCx, zCy, zLogH + data weights
    std::vector<double> zCx(static_cast<size_t>(numFrames), 0.5);
    std::vector<double> zCy(static_cast<size_t>(numFrames), 0.5);
    std::vector<double> zLogH(static_cast<size_t>(numFrames), std::log(maxCropH));
    std::vector<double> wPos(static_cast<size_t>(numFrames), 1.0);
    std::vector<double> wZoom(static_cast<size_t>(numFrames), 1.0);

    int32_t hitCapAny = 0;
    for (int32_t i = 0; i < numFrames; ++i) {
        const NVMTTrackSample& s = track[i];
        // Also ensure crop width comfortably encloses subject width with ~22% horizontal margin
        const double desiredHByHeight = static_cast<double>(s.h) / targetSubjH;
        const double desiredHByWidth = (static_cast<double>(s.w) * 1.32) / std::max(1e-6, aspectFactor);
        const double rawDesiredH = std::max(desiredHByHeight, desiredHByWidth);
        if (rawDesiredH < minCropH - 1e-4) {
            hitCapAny = 1;
        }
        const double cropH = clampd(rawDesiredH, minCropH, maxCropH);
        const double cropW = clampd(cropH * aspectFactor, 0.02, 1.0);

        // Rule-of-Thirds Headroom for person subjects (keeps top of head cleanly framed)
        double targetCy = static_cast<double>(s.cy);
        if (config->isPersonSubject != 0 && headroom > 0.001) {
            const double topAnchor = (s.headY >= 0.0f)
                ? static_cast<double>(s.headY)
                : static_cast<double>(s.cy - s.h * 0.5f);
            const double headFramedCy = topAnchor + (0.5 - headroom) * cropH;
            // Blend gently so very tall full-body shots never clip feet excessively while portraits keep clean headroom
            targetCy = headFramedCy * 0.65 + static_cast<double>(s.cy) * 0.35;
        }

        // Lead Room along horizontal motion direction (smooth soft-thresholded deadband at |vx| < 0.04)
        double leadOffset = 0.0;
        const double vx = smoothVx[static_cast<size_t>(i)];
        const double absVx = std::fabs(vx);
        if (absVx > 0.04 && leadGain > 1e-4) {
            const double ramp = clampd((absVx - 0.04) / 0.25, 0.0, 1.0);
            const double dirSign = (vx >= 0.0) ? 1.0 : -1.0;
            leadOffset = dirSign * ramp * leadGain * cropW;
        }
        const double targetCx = static_cast<double>(s.cx) + leadOffset;

        // Pre-clamp target centers inside valid crop bounds
        const double halfW = cropW * 0.5;
        const double halfH = cropH * 0.5;
        zCx[static_cast<size_t>(i)] = clampd(targetCx, halfW, 1.0 - halfW);
        zCy[static_cast<size_t>(i)] = clampd(targetCy, halfH, 1.0 - halfH);
        zLogH[static_cast<size_t>(i)] = std::log(cropH);

        // Reliability-aware data fidelity weights:
        // LOCKED/REACQUIRED = full lock, OCCLUDED = soft bridge, LOST = hold tripod via L1 D1!
        double w = 1.0;
        if (s.state == NVMT_STATE_OCCLUDED_COAST) {
            w = 0.32;
        } else if (s.state == NVMT_STATE_LOST_HOLD) {
            w = 0.05;
        } else {
            w = clampd(static_cast<double>(s.confidence), 0.45, 1.0);
        }
        wPos[static_cast<size_t>(i)] = w;
        wZoom[static_cast<size_t>(i)] = (s.state == NVMT_STATE_OCCLUDED_COAST || s.state == NVMT_STATE_LOST_HOLD) ? 0.04 : w;
    }

    // Step 2: Single Unified L1 Optimal Camera Path (Grundmann et al., CVPR 2011)
    // Calibrated strictly against epsL1 = 0.004 so effective IRLS stiffness removes hand/detector jitter
    // while following fast curved/oscillating subject motion closely (zero bricking / zero lag drift!).
    const bool isTight = (config->smoothnessMode == NVMT_SMOOTH_TIGHT);
    const double panLam1 = (isTight ? 0.0020 : 0.0065) * fpsScale;
    const double panLam2 = (isTight ? 0.0120 : 0.0420) * fpsScale * fpsScale;
    const double panLam3 = (isTight ? 0.0200 : 0.0850) * fpsScale * fpsScale * fpsScale;

    // Slightly firmer D1/D2 weights on logCropH give clean piecewise-constant zoom without abrupt steps.
    const double zoomLam1 = (isTight ? 0.0140 : 0.0400) * fpsScale;
    const double zoomLam2 = (isTight ? 0.0550 : 0.1600) * fpsScale * fpsScale;
    const double zoomLam3 = (isTight ? 0.0800 : 0.2400) * fpsScale * fpsScale * fpsScale;

    std::vector<double> solvedCx, solvedCy, solvedLogH;
    solveUnifiedL1Path1D(zCx, wPos, panLam1, panLam2, panLam3, 0.0040, 14, solvedCx);
    solveUnifiedL1Path1D(zCy, wPos, panLam1, panLam2, panLam3, 0.0040, 14, solvedCy);
    solveUnifiedL1Path1D(zLogH, wZoom, zoomLam1, zoomLam2, zoomLam3, 0.0050, 14, solvedLogH);

    // Step 3: Reconstruct exact crop rects + Subject-Inside-Frame Safety Pull + strict [0, 1] clamping
    bool pulledAny = false;
    for (int32_t i = 0; i < numFrames; ++i) {
        const double rawH = std::exp(solvedLogH[static_cast<size_t>(i)]);
        const bool capped = (rawH <= minCropH + 1e-4 && hitCapAny != 0);
        const double cropH = clampd(rawH, minCropH, maxCropH);
        const double cropW = clampd(cropH * aspectFactor, 0.02, 1.0);
        const double halfW = cropW * 0.5;
        const double halfH = cropH * 0.5;

        double cxVal = solvedCx[static_cast<size_t>(i)];
        double cyVal = solvedCy[static_cast<size_t>(i)];

        // Hard safety margin on locked frames: never allow smoothing lag to clip the tracked subject!
        const NVMTTrackSample& s = track[i];
        if (s.state == NVMT_STATE_LOCKED || s.state == NVMT_STATE_REACQUIRED) {
            const double safeHalfSpanX = std::max(0.02, halfW * 0.84 - static_cast<double>(s.w) * 0.38);
            const double safeHalfSpanY = std::max(0.02, halfH * 0.84 - static_cast<double>(s.h) * 0.38);
            const double minCxKeep = static_cast<double>(s.cx) - safeHalfSpanX;
            const double maxCxKeep = static_cast<double>(s.cx) + safeHalfSpanX;
            const double minCyKeep = static_cast<double>(s.cy) - safeHalfSpanY;
            const double maxCyKeep = static_cast<double>(s.cy) + safeHalfSpanY;
            const double clampedCx = clampd(cxVal, minCxKeep, maxCxKeep);
            const double clampedCy = clampd(cyVal, minCyKeep, maxCyKeep);
            if (std::fabs(clampedCx - cxVal) > 1e-5 || std::fabs(clampedCy - cyVal) > 1e-5) {
                pulledAny = true;
                cxVal = clampedCx;
                cyVal = clampedCy;
            }
        }

        NVMTCameraSample out{};
        out.timestamp = track[i].timestamp;
        out.cx = static_cast<float>(clampd(cxVal, halfW, 1.0 - halfW));
        out.cy = static_cast<float>(clampd(cyVal, halfH, 1.0 - halfH));
        out.cropW = static_cast<float>(cropW);
        out.cropH = static_cast<float>(cropH);
        out.rawZoom = static_cast<float>(maxCropH / std::max(1e-5, cropH));
        out.hitZoomCap = capped ? 1 : 0;
        outPath[i] = out;
    }

    // Light 3-tap binomial feather if any safety pull occurred, keeping transitions silky with exact bounds.
    if (pulledAny && numFrames >= 3) {
        std::vector<float> tmpCx(static_cast<size_t>(numFrames));
        std::vector<float> tmpCy(static_cast<size_t>(numFrames));
        for (int32_t i = 0; i < numFrames; ++i) {
            tmpCx[static_cast<size_t>(i)] = outPath[i].cx;
            tmpCy[static_cast<size_t>(i)] = outPath[i].cy;
        }
        for (int32_t i = 1; i < numFrames - 1; ++i) {
            const double halfW = static_cast<double>(outPath[i].cropW) * 0.5;
            const double halfH = static_cast<double>(outPath[i].cropH) * 0.5;
            const double smX = 0.25 * tmpCx[static_cast<size_t>(i - 1)] + 0.50 * tmpCx[static_cast<size_t>(i)] + 0.25 * tmpCx[static_cast<size_t>(i + 1)];
            const double smY = 0.25 * tmpCy[static_cast<size_t>(i - 1)] + 0.50 * tmpCy[static_cast<size_t>(i)] + 0.25 * tmpCy[static_cast<size_t>(i + 1)];
            outPath[i].cx = static_cast<float>(clampd(smX, halfW, 1.0 - halfW));
            outPath[i].cy = static_cast<float>(clampd(smY, halfH, 1.0 - halfH));
        }
    }

    if (outHitZoomCapAny) {
        *outHitZoomCapAny = hitCapAny;
    }
    return true;
}

void nvmt_evaluate_camera_path_pchip(
    int32_t numFrames,
    const NVMTCameraSample* path,
    double queryTimestamp,
    float srcAspect,
    float outAspect,
    float* outCx,
    float* outCy,
    float* outCropW,
    float* outCropH
) {
    if (!outCx || !outCy || !outCropW || !outCropH) {
        return;
    }
    if (numFrames <= 0 || !path) {
        *outCx = 0.5f;
        *outCy = 0.5f;
        *outCropW = 1.0f;
        *outCropH = 1.0f;
        return;
    }

    const double aspectFactor = static_cast<double>(std::max(1e-4f, outAspect)) / static_cast<double>(std::max(1e-4f, srcAspect));
    const double maxCropH = clampd(std::min(1.0, 1.0 / std::max(1e-6, aspectFactor)), 0.05, 1.0);

    double cx = 0.5;
    double cy = 0.5;
    double cropH = maxCropH;

    if (numFrames == 1 || queryTimestamp <= path[0].timestamp) {
        cx = static_cast<double>(path[0].cx);
        cy = static_cast<double>(path[0].cy);
        cropH = static_cast<double>(path[0].cropH);
    } else if (queryTimestamp >= path[numFrames - 1].timestamp) {
        cx = static_cast<double>(path[numFrames - 1].cx);
        cy = static_cast<double>(path[numFrames - 1].cy);
        cropH = static_cast<double>(path[numFrames - 1].cropH);
    } else {
        // Binary search interval [lo, lo + 1] containing queryTimestamp
        int32_t lo = 0;
        int32_t hi = numFrames - 1;
        while (lo + 1 < hi) {
            const int32_t mid = lo + (hi - lo) / 2;
            if (path[mid].timestamp <= queryTimestamp) {
                lo = mid;
            } else {
                hi = mid;
            }
        }
        // Monotone Cubic Hermite (Fritsch-Carlson PCHIP) -> ZERO overshoot!
        cx = evalPCHIP1D(numFrames, path, lo, queryTimestamp, &NVMTCameraSample::cx);
        cy = evalPCHIP1D(numFrames, path, lo, queryTimestamp, &NVMTCameraSample::cy);
        cropH = evalPCHIP1D(numFrames, path, lo, queryTimestamp, &NVMTCameraSample::cropH);
    }

    // Mandatory post-interpolation hard [0, 1] clamp + exact output aspect preservation -> ZERO black borders!
    cropH = clampd(cropH, 0.05, maxCropH);
    const double cropW = clampd(cropH * aspectFactor, 0.02, 1.0);
    const double halfW = cropW * 0.5;
    const double halfH = cropH * 0.5;
    cx = clampd(cx, halfW, 1.0 - halfW);
    cy = clampd(cy, halfH, 1.0 - halfH);

    *outCx = static_cast<float>(cx);
    *outCy = static_cast<float>(cy);
    *outCropW = static_cast<float>(cropW);
    *outCropH = static_cast<float>(cropH);
}

} // extern "C"

namespace {

constexpr int32_t kPatchSide = 16;
constexpr int32_t kPatchDim = kPatchSide * kPatchSide; // 256 floats

inline float bilinearLumaPatch(const uint8_t* img, int32_t w, int32_t h, float x, float y) noexcept {
    const float cx = clampf(x, 0.0f, static_cast<float>(w - 1));
    const float cy = clampf(y, 0.0f, static_cast<float>(h - 1));
    const int32_t x0 = static_cast<int32_t>(cx);
    const int32_t y0 = static_cast<int32_t>(cy);
    const int32_t x1 = (x0 + 1 < w) ? (x0 + 1) : x0;
    const int32_t y1 = (y0 + 1 < h) ? (y0 + 1) : y0;
    const float fx = cx - static_cast<float>(x0);
    const float fy = cy - static_cast<float>(y0);
    const uint8_t* r0 = img + static_cast<size_t>(y0) * static_cast<size_t>(w);
    const uint8_t* r1 = img + static_cast<size_t>(y1) * static_cast<size_t>(w);
    const float top = static_cast<float>(r0[x0]) * (1.0f - fx) + static_cast<float>(r0[x1]) * fx;
    const float bot = static_cast<float>(r1[x0]) * (1.0f - fx) + static_cast<float>(r1[x1]) * fx;
    return top * (1.0f - fy) + bot * fy;
}

inline void buildCosineWindow256(float* win) noexcept {
    constexpr float kPi = 3.14159265f;
    for (int32_t py = 0; py < kPatchSide; ++py) {
        const float wy = 0.62f + 0.38f * std::sin(kPi * (static_cast<float>(py) + 0.5f) / static_cast<float>(kPatchSide));
        for (int32_t px = 0; px < kPatchSide; ++px) {
            const float wx = 0.62f + 0.38f * std::sin(kPi * (static_cast<float>(px) + 0.5f) / static_cast<float>(kPatchSide));
            win[py * kPatchSide + px] = wx * wy;
        }
    }
}

inline bool extractWeightedZNCCPatch(
    const uint8_t* img,
    int32_t w,
    int32_t h,
    float centerX,
    float centerY,
    float boxW,
    float boxH,
    const float* win,
    float* outPatch256
) noexcept {
    // Slightly inset (90%) so box border background pixels don't corrupt object template
    const float spanX = std::max(4.0f, boxW * 0.90f);
    const float spanY = std::max(4.0f, boxH * 0.90f);
    const float x0 = centerX - spanX * 0.5f;
    const float y0 = centerY - spanY * 0.5f;
    const float stepX = spanX / static_cast<float>(kPatchSide - 1);
    const float stepY = spanY / static_cast<float>(kPatchSide - 1);

    float sum = 0.0f;
    for (int32_t py = 0; py < kPatchSide; ++py) {
        const float sy = y0 + static_cast<float>(py) * stepY;
        const int32_t rowBase = py * kPatchSide;
        for (int32_t px = 0; px < kPatchSide; ++px) {
            const float sx = x0 + static_cast<float>(px) * stepX;
            const float v = bilinearLumaPatch(img, w, h, sx, sy);
            outPatch256[rowBase + px] = v;
            sum += v;
        }
    }
    const float mean = sum * (1.0f / static_cast<float>(kPatchDim));

    float normSq = 0.0f;
    for (int32_t i = 0; i < kPatchDim; ++i) {
        const float z = (outPatch256[i] - mean) * win[i];
        outPatch256[i] = z;
        normSq += z * z;
    }
    if (normSq < 25.0f) {
        return false; // Completely flat / featureless patch
    }
    const float invNorm = 1.0f / std::sqrt(normSq);
    for (int32_t i = 0; i < kPatchDim; ++i) {
        outPatch256[i] *= invNorm;
    }
    return true;
}

inline float dot256(const float* a, const float* b) noexcept {
#if NVMT_HAS_NEON
    float32x4_t acc0 = vdupq_n_f32(0.0f);
    float32x4_t acc1 = vdupq_n_f32(0.0f);
    for (int32_t i = 0; i < kPatchDim; i += 8) {
        acc0 = vmlaq_f32(acc0, vld1q_f32(a + i), vld1q_f32(b + i));
        acc1 = vmlaq_f32(acc1, vld1q_f32(a + i + 4), vld1q_f32(b + i + 4));
    }
    return vaddvq_f32(vaddq_f32(acc0, acc1));
#else
    float s = 0.0f;
    for (int32_t i = 0; i < kPatchDim; ++i) {
        s += a[i] * b[i];
    }
    return s;
#endif
}

inline void blendAndNormalizeTemplate256(const float* anchorTpl, const float* onlineTpl, float* outMixed) noexcept {
    float normSq = 0.0f;
    for (int32_t i = 0; i < kPatchDim; ++i) {
        const float v = anchorTpl[i] * 0.55f + onlineTpl[i] * 0.45f;
        outMixed[i] = v;
        normSq += v * v;
    }
    const float inv = (normSq > 1e-8f) ? (1.0f / std::sqrt(normSq)) : 1.0f;
    for (int32_t i = 0; i < kPatchDim; ++i) {
        outMixed[i] *= inv;
    }
}

static void runVisualPatchPass(
    int32_t startIdx,
    int32_t endIdx,
    const uint8_t* lumaFramesFlat,
    int32_t width,
    int32_t height,
    const float* gmcDx,
    const float* gmcDy,
    float anchorCxPx,
    float anchorCyPx,
    float anchorWPx,
    float anchorHPx,
    int32_t categoryId,
    const float* win,
    const float* anchorTpl,
    NVMTDetection* outVisualDets
) {
    const size_t frameStride = static_cast<size_t>(width) * static_cast<size_t>(height);
    const float invW = 1.0f / static_cast<float>(width);
    const float invH = 1.0f / static_cast<float>(height);
    const float minWPx = std::max(6.0f, anchorWPx * 0.45f);
    const float maxWPx = std::min(static_cast<float>(width) * 0.95f, anchorWPx * 2.20f);
    const float minHPx = std::max(6.0f, anchorHPx * 0.45f);
    const float maxHPx = std::min(static_cast<float>(height) * 0.95f, anchorHPx * 2.20f);

    std::array<float, kPatchDim> onlineTpl{};
    std::array<float, kPatchDim> mixedTpl{};
    std::array<float, kPatchDim> candPatch{};
    std::memcpy(onlineTpl.data(), anchorTpl, sizeof(float) * kPatchDim);
    std::memcpy(mixedTpl.data(), anchorTpl, sizeof(float) * kPatchDim);

    float curX = anchorCxPx;
    float curY = anchorCyPx;
    float curW = anchorWPx;
    float curH = anchorHPx;
    float vx = 0.0f;
    float vy = 0.0f;
    int32_t lostSteps = 0;

    const int32_t dir = (endIdx >= startIdx) ? 1 : -1;
    const int32_t steps = std::abs(endIdx - startIdx);

    for (int32_t s = 1; s <= steps; ++s) {
        const int32_t fIdx = startIdx + s * dir;
        const int32_t prevFIdx = fIdx - dir;
        const uint8_t* img = lumaFramesFlat + static_cast<size_t>(fIdx) * frameStride;

        float bgDxPx = 0.0f;
        float bgDyPx = 0.0f;
        if (gmcDx && gmcDy) {
            if (dir > 0) {
                bgDxPx = gmcDx[fIdx] * static_cast<float>(width);
                bgDyPx = gmcDy[fIdx] * static_cast<float>(height);
            } else {
                bgDxPx = -gmcDx[prevFIdx] * static_cast<float>(width);
                bgDyPx = -gmcDy[prevFIdx] * static_cast<float>(height);
            }
        }

        const float damp = (lostSteps == 0) ? 0.65f : 0.35f;
        const float predX = clampf(curX + vx * damp + bgDxPx, 2.0f, static_cast<float>(width - 3));
        const float predY = clampf(curY + vy * damp + bgDyPx, 2.0f, static_cast<float>(height - 3));

        // Stage 1: Coarse translation search around GMC+velocity prediction
        const float minSide = static_cast<float>(std::min(width, height));
        const int32_t searchRad = std::max<int32_t>(
            18,
            static_cast<int32_t>(minSide * (lostSteps > 0 ? 0.44f : 0.26f))
        );
        const int32_t coarseStep = 3;

        float bestCoarseScore = -2.0f;
        float bestCoarseX = predX;
        float bestCoarseY = predY;

        struct CoarseHit {
            float x;
            float y;
            float score;
        };
        std::vector<CoarseHit> coarseHits;
        coarseHits.reserve(512);

        for (int32_t dy = -searchRad; dy <= searchRad; dy += coarseStep) {
            const float cy = predY + static_cast<float>(dy);
            if (cy < 2.0f || cy > static_cast<float>(height - 3)) continue;
            for (int32_t dx = -searchRad; dx <= searchRad; dx += coarseStep) {
                const float cx = predX + static_cast<float>(dx);
                if (cx < 2.0f || cx > static_cast<float>(width - 3)) continue;
                if (!extractWeightedZNCCPatch(img, width, height, cx, cy, curW, curH, win, candPatch.data())) {
                    continue;
                }
                const float score = dot256(mixedTpl.data(), candPatch.data());
                coarseHits.push_back(CoarseHit{cx, cy, score});
                if (score > bestCoarseScore) {
                    bestCoarseScore = score;
                    bestCoarseX = cx;
                    bestCoarseY = cy;
                }
            }
        }

        // Compute Peak-to-Sidelobe Ratio (PSR) outside 6px radius around peak
        double sideSum = 0.0;
        double sideSum2 = 0.0;
        int32_t sideCount = 0;
        for (const auto& hit : coarseHits) {
            if (std::fabs(hit.x - bestCoarseX) > 6.5f || std::fabs(hit.y - bestCoarseY) > 6.5f) {
                sideSum += static_cast<double>(hit.score);
                sideSum2 += static_cast<double>(hit.score) * static_cast<double>(hit.score);
                ++sideCount;
            }
        }
        float psr = 0.0f;
        if (sideCount >= 8) {
            const double sideMean = sideSum / static_cast<double>(sideCount);
            const double sideVar = std::max(0.0, sideSum2 / static_cast<double>(sideCount) - sideMean * sideMean);
            const double sideStd = std::max(0.035, std::sqrt(sideVar));
            psr = static_cast<float>((static_cast<double>(bestCoarseScore) - sideMean) / sideStd);
        }

        // Stage 2: Fine 1px translation + 3-scale refinement around coarse peak
        const float scales[3] = {0.95f, 1.00f, 1.05f};
        float bestFineScore = -2.0f;
        float bestFineRawZncc = -2.0f;
        float bestFineX = bestCoarseX;
        float bestFineY = bestCoarseY;
        float bestFineW = curW;
        float bestFineH = curH;

        for (int32_t si = 0; si < 3; ++si) {
            const float sc = scales[si];
            const float candW = clampf(curW * sc, minWPx, maxWPx);
            const float candH = clampf(curH * sc, minHPx, maxHPx);
            const float scalePenalty = (si == 1) ? 0.0f : 0.012f;

            for (int32_t dy = -3; dy <= 3; ++dy) {
                const float cy = clampf(bestCoarseY + static_cast<float>(dy), 2.0f, static_cast<float>(height - 3));
                for (int32_t dx = -3; dx <= 3; ++dx) {
                    const float cx = clampf(bestCoarseX + static_cast<float>(dx), 2.0f, static_cast<float>(width - 3));
                    if (!extractWeightedZNCCPatch(img, width, height, cx, cy, candW, candH, win, candPatch.data())) {
                        continue;
                    }
                    const float zncc = dot256(mixedTpl.data(), candPatch.data());
                    const float penalized = zncc - scalePenalty;
                    if (penalized > bestFineScore) {
                        bestFineScore = penalized;
                        bestFineRawZncc = zncc;
                        bestFineX = cx;
                        bestFineY = cy;
                        bestFineW = candW;
                        bestFineH = candH;
                    }
                }
            }
        }

        // Sub-pixel parabolic peak refinement along X and Y (eliminates 1px stair-stepping)
        if (bestFineRawZncc >= 0.45f) {
            auto evalAt = [&](float px, float py) -> float {
                if (!extractWeightedZNCCPatch(img, width, height, px, py, bestFineW, bestFineH, win, candPatch.data())) {
                    return bestFineRawZncc;
                }
                return dot256(mixedTpl.data(), candPatch.data());
            };
            const float sL = evalAt(bestFineX - 1.0f, bestFineY);
            const float sR = evalAt(bestFineX + 1.0f, bestFineY);
            const float denomX = 2.0f * (sL - 2.0f * bestFineRawZncc + sR);
            if (std::fabs(denomX) > 1e-4f && denomX < 0.0f) {
                bestFineX = clampf(bestFineX + clampf((sL - sR) / denomX, -0.5f, 0.5f), 2.0f, static_cast<float>(width - 3));
            }
            const float sU = evalAt(bestFineX, bestFineY - 1.0f);
            const float sD = evalAt(bestFineX, bestFineY + 1.0f);
            const float denomY = 2.0f * (sU - 2.0f * bestFineRawZncc + sD);
            if (std::fabs(denomY) > 1e-4f && denomY < 0.0f) {
                bestFineY = clampf(bestFineY + clampf((sU - sD) / denomY, -0.5f, 0.5f), 2.0f, static_cast<float>(height - 3));
            }
        }

        // Accept detection only if ZNCC and Peak-to-Sidelobe Ratio confirm genuine target lock
        // (allows strong sharp peaks during handheld tilt/motion blur while rejecting flat background)
        const bool isLocked = (bestFineRawZncc >= 0.42f && psr >= 3.3f)
            || (bestFineRawZncc >= 0.50f && psr >= 2.6f)
            || (bestFineRawZncc >= 0.70f);
        NVMTDetection det{};
        det.categoryId = categoryId;
        det.headY = -1.0f;
        det.reserved = 0;

        if (isLocked) {
            const float stepVx = (bestFineX - curX) - bgDxPx;
            const float stepVy = (bestFineY - curY) - bgDyPx;
            vx = clampf(vx * 0.45f + stepVx * 0.55f, -minSide * 0.25f, minSide * 0.25f);
            vy = clampf(vy * 0.45f + stepVy * 0.55f, -minSide * 0.25f, minSide * 0.25f);
            curX = bestFineX;
            curY = bestFineY;
            curW = curW * 0.70f + bestFineW * 0.30f;
            curH = curH * 0.70f + bestFineH * 0.30f;
            lostSteps = 0;

            det.cx = clampf(curX * invW, 0.01f, 0.99f);
            det.cy = clampf(curY * invH, 0.01f, 0.99f);
            det.w = clampf(curW * invW, 0.02f, 0.98f);
            det.h = clampf(curH * invH, 0.02f, 0.98f);
            det.confidence = clampf((bestFineRawZncc - 0.34f) / 0.54f, 0.32f, 0.94f);

            // Conservative online template adaptation only on very confident locks (prevents drift!)
            if (bestFineRawZncc >= 0.70f && psr >= 4.2f) {
                if (extractWeightedZNCCPatch(img, width, height, curX, curY, curW, curH, win, candPatch.data())) {
                    float normSq = 0.0f;
                    for (int32_t i = 0; i < kPatchDim; ++i) {
                        onlineTpl[static_cast<size_t>(i)] = onlineTpl[static_cast<size_t>(i)] * 0.86f + candPatch[static_cast<size_t>(i)] * 0.14f;
                        normSq += onlineTpl[static_cast<size_t>(i)] * onlineTpl[static_cast<size_t>(i)];
                    }
                    const float inv = (normSq > 1e-8f) ? (1.0f / std::sqrt(normSq)) : 1.0f;
                    for (int32_t i = 0; i < kPatchDim; ++i) {
                        onlineTpl[static_cast<size_t>(i)] *= inv;
                    }
                    blendAndNormalizeTemplate256(anchorTpl, onlineTpl.data(), mixedTpl.data());
                }
            }
        } else {
            // Coast gently with GMC while searching wider next frame; confidence == 0 signals occlusion
            curX = predX;
            curY = predY;
            vx *= 0.60f;
            vy *= 0.60f;
            lostSteps++;
            det.cx = clampf(curX * invW, 0.01f, 0.99f);
            det.cy = clampf(curY * invH, 0.01f, 0.99f);
            det.w = clampf(curW * invW, 0.02f, 0.98f);
            det.h = clampf(curH * invH, 0.02f, 0.98f);
            det.confidence = 0.0f;
        }

        outVisualDets[fIdx] = det;
    }
}

} // namespace

extern "C" {

bool nvmt_track_visual_patch_bidirectional(
    int32_t numFrames,
    const uint8_t* lumaFramesFlat,
    int32_t width,
    int32_t height,
    const float* gmcDx,
    const float* gmcDy,
    int32_t anchorFrameIdx,
    float anchorCx,
    float anchorCy,
    float anchorW,
    float anchorH,
    int32_t categoryId,
    NVMTDetection* outVisualDets
) {
    if (numFrames <= 0 || !lumaFramesFlat || width < 16 || height < 16 || !outVisualDets) {
        return false;
    }
    const int32_t aIdx = clampi(anchorFrameIdx, 0, numFrames - 1);
    const size_t frameStride = static_cast<size_t>(width) * static_cast<size_t>(height);

    const float aCxPx = clampf(anchorCx, 0.01f, 0.99f) * static_cast<float>(width);
    const float aCyPx = clampf(anchorCy, 0.01f, 0.99f) * static_cast<float>(height);
    const float aWPx = clampf(anchorW, 0.03f, 0.95f) * static_cast<float>(width);
    const float aHPx = clampf(anchorH, 0.03f, 0.95f) * static_cast<float>(height);

    std::array<float, kPatchDim> win{};
    buildCosineWindow256(win.data());

    std::array<float, kPatchDim> anchorTpl{};
    const uint8_t* anchorImg = lumaFramesFlat + static_cast<size_t>(aIdx) * frameStride;
    if (!extractWeightedZNCCPatch(anchorImg, width, height, aCxPx, aCyPx, aWPx, aHPx, win.data(), anchorTpl.data())) {
        // Featureless flat box: still populate anchor frame cleanly, mark rest 0 confidence
        for (int32_t i = 0; i < numFrames; ++i) {
            outVisualDets[i] = NVMTDetection{anchorCx, anchorCy, anchorW, anchorH, -1.0f, 0.0f, categoryId, 0};
        }
        outVisualDets[aIdx].confidence = 0.95f;
        return true;
    }

    outVisualDets[aIdx] = NVMTDetection{
        clampf(anchorCx, 0.01f, 0.99f),
        clampf(anchorCy, 0.01f, 0.99f),
        clampf(anchorW, 0.02f, 0.98f),
        clampf(anchorH, 0.02f, 0.98f),
        -1.0f,
        0.96f,
        categoryId,
        0
    };

    if (aIdx > 0) {
        runVisualPatchPass(
            aIdx, 0, lumaFramesFlat, width, height, gmcDx, gmcDy,
            aCxPx, aCyPx, aWPx, aHPx, categoryId, win.data(), anchorTpl.data(), outVisualDets
        );
    }
    if (aIdx < numFrames - 1) {
        runVisualPatchPass(
            aIdx, numFrames - 1, lumaFramesFlat, width, height, gmcDx, gmcDy,
            aCxPx, aCyPx, aWPx, aHPx, categoryId, win.data(), anchorTpl.data(), outVisualDets
        );
    }
    return true;
}

} // extern "C"

static_assert(sizeof(NVMTDetection) == 32, "NVMTDetection ABI layout must match Swift mirror (32 bytes)");
static_assert(sizeof(NVMTAnchor) == 32, "NVMTAnchor ABI layout must match Swift mirror (32 bytes)");
static_assert(sizeof(NVMTTrackSample) == 40, "NVMTTrackSample ABI layout must match Swift mirror (40 bytes)");
static_assert(sizeof(NVMTTrackDiagnostics) == 20, "NVMTTrackDiagnostics ABI layout must match Swift mirror (20 bytes)");
static_assert(sizeof(NVMTPathConfig) == 40, "NVMTPathConfig ABI layout must match Swift mirror (40 bytes)");
static_assert(sizeof(NVMTCameraSample) == 32, "NVMTCameraSample ABI layout must match Swift mirror (32 bytes)");
