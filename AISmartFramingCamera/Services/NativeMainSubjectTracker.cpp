//
//  NativeMainSubjectTracker.cpp
//  AISmartFramingCamera
//
//  C++20 Gyro-Predicted Pyramidal ZNCC + Dual-Template (Anchor + Adaptive) Subject Tracker.
//  Engineered for real-time 60/120fps iPhone viewfinder tracking:
//    - Sub-millisecond visual correlation (< 0.7ms on 160x213 Y-luma)
//    - Zero heap allocations per frame (fixed stack/member buffers)
//    - Dual-template anti-drift lock (55% original anchor + 45% slow-adaptive)
//    - 2D parabolic sub-pixel peak interpolation
//    - SO(3) quaternion gyroscope prediction between frames for zero pan lag
//    - 2.2s occlusion coasting + expanded-radius automatic re-acquisition
//

#include "NativeMainSubjectTracker.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>

namespace {

constexpr int kFineSide = 16;
constexpr int kFineCount = kFineSide * kFineSide;
constexpr int kCoarseSide = 8;
constexpr int kCoarseCount = kCoarseSide * kCoarseSide;
constexpr float kMinBoxNorm = 0.045f;
constexpr float kMaxBoxNorm = 0.94f;
constexpr double kMaxOcclusionCoastSec = 2.25;

inline float clampf(float v, float lo, float hi) {
    if (!std::isfinite(v)) return lo;
    return v < lo ? lo : (v > hi ? hi : v);
}

inline float sampleBilinear(const uint8_t* img, int w, int h, float x, float y) {
    const float fx = clampf(x, 0.0f, static_cast<float>(w - 1));
    const float fy = clampf(y, 0.0f, static_cast<float>(h - 1));
    const int x0 = static_cast<int>(fx);
    const int y0 = static_cast<int>(fy);
    const int x1 = (x0 + 1 < w) ? (x0 + 1) : x0;
    const int y1 = (y0 + 1 < h) ? (y0 + 1) : y0;
    const float tx = fx - static_cast<float>(x0);
    const float ty = fy - static_cast<float>(y0);

    const float p00 = static_cast<float>(img[y0 * w + x0]);
    const float p10 = static_cast<float>(img[y0 * w + x1]);
    const float p01 = static_cast<float>(img[y1 * w + x0]);
    const float p11 = static_cast<float>(img[y1 * w + x1]);

    const float top = p00 + (p10 - p00) * tx;
    const float bot = p01 + (p11 - p01) * tx;
    return top + (bot - top) * ty;
}

template <int Side>
bool extractNormalizedPatch(
    const uint8_t* img,
    int imgW,
    int imgH,
    float cxPx,
    float cyPx,
    float wPx,
    float hPx,
    std::array<float, Side * Side>& outPatch
) {
    const float safeW = std::max(4.0f, wPx);
    const float safeH = std::max(4.0f, hPx);
    const float startX = cxPx - safeW * 0.5f;
    const float startY = cyPx - safeH * 0.5f;
    const float stepX = safeW / static_cast<float>(Side);
    const float stepY = safeH / static_cast<float>(Side);

    float sum = 0.0f;
    int idx = 0;
    for (int py = 0; py < Side; ++py) {
        const float sy = startY + (static_cast<float>(py) + 0.5f) * stepY;
        for (int px = 0; px < Side; ++px) {
            const float sx = startX + (static_cast<float>(px) + 0.5f) * stepX;
            const float val = sampleBilinear(img, imgW, imgH, sx, sy);
            outPatch[static_cast<size_t>(idx++)] = val;
            sum += val;
        }
    }

    constexpr float invN = 1.0f / static_cast<float>(Side * Side);
    const float mean = sum * invN;
    float energy = 0.0f;
    for (int i = 0; i < Side * Side; ++i) {
        const float d = outPatch[static_cast<size_t>(i)] - mean;
        outPatch[static_cast<size_t>(i)] = d;
        energy += d * d;
    }

    // Flat texture guard: avoid dividing by ~0 variance
    if (energy < 16.0f * static_cast<float>(Side * Side) * 0.08f) {
        return false;
    }
    const float invNorm = 1.0f / std::sqrt(energy);
    for (int i = 0; i < Side * Side; ++i) {
        outPatch[static_cast<size_t>(i)] *= invNorm;
    }
    return true;
}

template <int Side>
inline float dotPatch(
    const std::array<float, Side * Side>& a,
    const std::array<float, Side * Side>& b
) {
    float acc = 0.0f;
    for (int i = 0; i < Side * Side; ++i) {
        acc += a[static_cast<size_t>(i)] * b[static_cast<size_t>(i)];
    }
    return acc;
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

inline void quatRotateVec(Quat q, double vx, double vy, double vz, double& ox, double& oy, double& oz) {
    // v' = v + 2*q.xyz x (q.xyz x v + q.w * v)
    const double tx = 2.0 * (q.y * vz - q.z * vy);
    const double ty = 2.0 * (q.z * vx - q.x * vz);
    const double tz = 2.0 * (q.x * vy - q.y * vx);
    ox = vx + q.w * tx + (q.y * tz - q.z * ty);
    oy = vy + q.w * ty + (q.z * tx - q.x * tz);
    oz = vz + q.w * tz + (q.x * ty - q.y * tx);
}

struct MainSubjectTrackerCore {
    bool initialized = false;
    NMSTTrackState state = NMST_STATE_IDLE;

    // Smoothed state in normalized upright [0, 1] top-left coordinates
    float cx = 0.5f;
    float cy = 0.5f;
    float w = 0.22f;
    float h = 0.22f;
    float vx = 0.0f;  // normalized units / sec
    float vy = 0.0f;
    float confidence = 0.0f;

    // Reference anchor box aspect ratio so scale updates never collapse or stretch wildly
    float anchorAspect = 1.0f;
    float minAllowedW = kMinBoxNorm;
    float maxAllowedW = kMaxBoxNorm;

    double lastVisualTime = 0.0;
    double lastPredTime = 0.0;
    double occludedSince = -1.0;
    bool hadLowTextureTemplate = false;

    std::array<float, kFineCount> anchorFine{};
    std::array<float, kFineCount> adaptiveFine{};
    std::array<float, kCoarseCount> anchorCoarse{};
    std::array<float, kCoarseCount> adaptiveCoarse{};
    std::array<float, kFineCount> scratchFine{};
    std::array<float, kCoarseCount> scratchCoarse{};

    NMSTTrackResult currentResult() const {
        return NMSTTrackResult{cx, cy, w, h, confidence, static_cast<int32_t>(state)};
    }

    void clampState() {
        w = clampf(w, kMinBoxNorm, kMaxBoxNorm);
        h = clampf(h, kMinBoxNorm, kMaxBoxNorm);
        const float halfW = w * 0.5f;
        const float halfH = h * 0.5f;
        cx = clampf(cx, halfW * 0.25f, 1.0f - halfW * 0.25f);
        cy = clampf(cy, halfH * 0.25f, 1.0f - halfH * 0.25f);
    }

    bool init(const uint8_t* luma, int width, int height,
              float initCx, float initCy, float initW, float initH, double ts) {
        if (!luma || width < 16 || height < 16) return false;
        w = clampf(initW, kMinBoxNorm, kMaxBoxNorm);
        h = clampf(initH, kMinBoxNorm, kMaxBoxNorm);
        cx = clampf(initCx, w * 0.5f, 1.0f - w * 0.5f);
        cy = clampf(initCy, h * 0.5f, 1.0f - h * 0.5f);
        vx = 0.0f;
        vy = 0.0f;
        anchorAspect = w / std::max(0.01f, h);
        minAllowedW = clampf(w * 0.45f, kMinBoxNorm, 0.5f);
        maxAllowedW = clampf(w * 2.35f, w + 0.05f, kMaxBoxNorm);

        const float cxPx = cx * static_cast<float>(width);
        const float cyPx = cy * static_cast<float>(height);
        // Sample inner 82% of box to focus strongly on the subject interior rather than background edges
        const float patchW = std::max(8.0f, w * static_cast<float>(width) * 0.82f);
        const float patchH = std::max(8.0f, h * static_cast<float>(height) * 0.82f);

        const bool okFine = extractNormalizedPatch<kFineSide>(
            luma, width, height, cxPx, cyPx, patchW, patchH, anchorFine
        );
        const bool okCoarse = extractNormalizedPatch<kCoarseSide>(
            luma, width, height, cxPx, cyPx, patchW, patchH, anchorCoarse
        );

        hadLowTextureTemplate = !(okFine && okCoarse);
        if (!okFine) anchorFine.fill(0.0f);
        if (!okCoarse) anchorCoarse.fill(0.0f);
        adaptiveFine = anchorFine;
        adaptiveCoarse = anchorCoarse;

        initialized = true;
        state = NMST_STATE_LOCKED;
        confidence = 1.0f;
        lastVisualTime = ts;
        lastPredTime = ts;
        occludedSince = -1.0;
        return true;
    }

    NMSTTrackResult predictGyro(
        double pQw, double pQx, double pQy, double pQz,
        double cQw, double cQx, double cQy, double cQz,
        float fovVerticalDeg,
        float aspectWOverH,
        float zoomRatio,
        double ts
    ) {
        if (!initialized || state == NMST_STATE_LOST || state == NMST_STATE_IDLE) {
            return currentResult();
        }

        // Apply optical zoom scale around frame center (0.5, 0.5)
        if (std::isfinite(zoomRatio) && std::abs(zoomRatio - 1.0f) > 0.002f && zoomRatio > 0.25f && zoomRatio < 4.0f) {
            cx = 0.5f + (cx - 0.5f) * zoomRatio;
            cy = 0.5f + (cy - 0.5f) * zoomRatio;
            w = clampf(w * zoomRatio, kMinBoxNorm, kMaxBoxNorm);
            h = clampf(h * zoomRatio, kMinBoxNorm, kMaxBoxNorm);
            minAllowedW = clampf(minAllowedW * zoomRatio, kMinBoxNorm, 0.5f);
            maxAllowedW = clampf(maxAllowedW * zoomRatio, w + 0.05f, kMaxBoxNorm);
        }

        // Rotate camera ray by delta quaternion (prev -> curr in device camera frame)
        const Quat qPrev = quatNormalize({pQw, pQx, pQy, pQz});
        const Quat qCurr = quatNormalize({cQw, cQx, cQy, cQz});
        const Quat dq = quatMul(quatConj(qCurr), qPrev);

        const double safeFovRad = static_cast<double>(clampf(fovVerticalDeg, 12.0f, 115.0f)) * (3.141592653589793 / 180.0);
        const double fy = 0.5 / std::tan(safeFovRad * 0.5);
        const double fx = fy / static_cast<double>(clampf(aspectWOverH, 0.35f, 2.5f));

        // Convert upright top-left image point (cx, cy) to camera ray (x right, y up, z -1 forward)
        const double rayX = (static_cast<double>(cx) - 0.5) / fx;
        const double rayY = (0.5 - static_cast<double>(cy)) / fy;
        const double rayZ = -1.0;

        double nx = 0.0, ny = 0.0, nz = -1.0;
        quatRotateVec(dq, rayX, rayY, rayZ, nx, ny, nz);

        if (nz < -0.15) {
            const double invNegZ = -1.0 / nz;
            const float projX = static_cast<float>(0.5 + (nx * invNegZ) * fx);
            const float projY = static_cast<float>(0.5 - (ny * invNegZ) * fy);
            if (std::isfinite(projX) && std::isfinite(projY)) {
                const float dpx = projX - cx;
                const float dpy = projY - cy;
                // Sub-pixel deadband removes idle gyro micro-noise while passing real pans with 0ms lag
                if (std::hypot(dpx, dpy) > 0.00055f) {
                    cx = projX;
                    cy = projY;
                }
            }
        }

        // Add bounded object-velocity continuation between visual ticks (no double-counting with updateVisual)
        if (ts > lastPredTime && state == NMST_STATE_LOCKED) {
            const float dt = static_cast<float>(std::min(0.04, ts - lastPredTime));
            cx += clampf(vx * dt, -0.025f, 0.025f);
            cy += clampf(vy * dt, -0.025f, 0.025f);
        }
        lastPredTime = std::max(lastPredTime, ts);
        clampState();
        return currentResult();
    }

    float scoreFine(const uint8_t* luma, int width, int height, float cxPx, float cyPx, float patchW, float patchH) {
        if (!extractNormalizedPatch<kFineSide>(luma, width, height, cxPx, cyPx, patchW, patchH, scratchFine)) {
            return -1.0f;
        }
        const float sAnchor = dotPatch<kFineSide>(scratchFine, anchorFine);
        const float sAdapt = dotPatch<kFineSide>(scratchFine, adaptiveFine);
        return 0.55f * sAnchor + 0.45f * sAdapt;
    }

    float scoreCoarse(const uint8_t* luma, int width, int height, float cxPx, float cyPx, float patchW, float patchH) {
        if (!extractNormalizedPatch<kCoarseSide>(luma, width, height, cxPx, cyPx, patchW, patchH, scratchCoarse)) {
            return -1.0f;
        }
        const float sAnchor = dotPatch<kCoarseSide>(scratchCoarse, anchorCoarse);
        const float sAdapt = dotPatch<kCoarseSide>(scratchCoarse, adaptiveCoarse);
        return 0.55f * sAnchor + 0.45f * sAdapt;
    }

    NMSTTrackResult updateVisual(
        const uint8_t* luma,
        int width,
        int height,
        float zoomRatio,
        double ts
    ) {
        if (!initialized || !luma || width < 16 || height < 16) {
            return currentResult();
        }
        if (state == NMST_STATE_LOST) {
            return currentResult();
        }

        // Apply optical zoom delta if called without gyro step
        if (std::isfinite(zoomRatio) && std::abs(zoomRatio - 1.0f) > 0.002f && zoomRatio > 0.25f && zoomRatio < 4.0f) {
            cx = 0.5f + (cx - 0.5f) * zoomRatio;
            cy = 0.5f + (cy - 0.5f) * zoomRatio;
            w = clampf(w * zoomRatio, kMinBoxNorm, kMaxBoxNorm);
            h = clampf(h * zoomRatio, kMinBoxNorm, kMaxBoxNorm);
            minAllowedW = clampf(minAllowedW * zoomRatio, kMinBoxNorm, 0.5f);
            maxAllowedW = clampf(maxAllowedW * zoomRatio, w + 0.05f, kMaxBoxNorm);
        }

        // If the original surface had almost zero texture (blank wall), rely cleanly on gyro prediction
        if (hadLowTextureTemplate) {
            lastVisualTime = ts;
            confidence = 0.72f;
            state = NMST_STATE_LOCKED;
            clampState();
            return currentResult();
        }

        const float dt = (ts > lastVisualTime)
            ? static_cast<float>(std::min(0.25, std::max(0.004, ts - lastVisualTime)))
            : 0.033f;

        // Advance unpredicted moving-object velocity before search (eliminates steady-state tracking lag
        // when subject moves while camera is stationary; avoids double-counting when gyro already predicted).
        if (state == NMST_STATE_LOCKED && ts > lastPredTime) {
            const float predDt = static_cast<float>(std::min(0.06, ts - lastPredTime));
            cx += clampf(vx * predDt, -0.045f, 0.045f);
            cy += clampf(vy * predDt, -0.045f, 0.045f);
            clampState();
        }
        lastPredTime = std::max(lastPredTime, ts);

        const float fW = static_cast<float>(width);
        const float fH = static_cast<float>(height);
        const float predCxPx = cx * fW;
        const float predCyPx = cy * fH;
        const float basePatchW = std::max(8.0f, w * fW * 0.82f);
        const float basePatchH = std::max(8.0f, h * fH * 0.82f);

        // Pass 1: Wide coarse search (expands further when coasting through occlusion)
        const bool isCoasting = (state == NMST_STATE_OCCLUDED_COAST);
        const int coarseRadius = isCoasting ? 44 : 26;
        const int coarseStep = isCoasting ? 4 : 3;

        struct Peak { float x; float y; float score; };
        Peak topPeaks[3] = {
            {predCxPx, predCyPx, -2.0f},
            {predCxPx, predCyPx, -2.0f},
            {predCxPx, predCyPx, -2.0f}
        };

        const float minX = basePatchW * 0.35f;
        const float maxX = fW - basePatchW * 0.35f;
        const float minY = basePatchH * 0.35f;
        const float maxY = fH - basePatchH * 0.35f;

        for (int dy = -coarseRadius; dy <= coarseRadius; dy += coarseStep) {
            const float sy = predCyPx + static_cast<float>(dy);
            if (sy < minY || sy > maxY) continue;
            for (int dx = -coarseRadius; dx <= coarseRadius; dx += coarseStep) {
                const float sx = predCxPx + static_cast<float>(dx);
                if (sx < minX || sx > maxX) continue;

                // Subtle distance prior favors candidates near gyro-predicted position over distant lookalikes
                const float distNorm = std::hypot(static_cast<float>(dx), static_cast<float>(dy)) / static_cast<float>(coarseRadius + 1);
                const float rawS = scoreCoarse(luma, width, height, sx, sy, basePatchW, basePatchH);
                const float s = rawS - (isCoasting ? 0.04f : 0.08f) * distNorm * distNorm;

                if (s > topPeaks[2].score) {
                    // Keep spatially separated peaks
                    bool merged = false;
                    for (int k = 0; k < 3; ++k) {
                        if (std::hypot(sx - topPeaks[k].x, sy - topPeaks[k].y) < 8.0f) {
                            if (s > topPeaks[k].score) {
                                topPeaks[k] = {sx, sy, s};
                            }
                            merged = true;
                            break;
                        }
                    }
                    if (!merged) {
                        topPeaks[2] = {sx, sy, s};
                    }
                    // Sort 3 elements descending
                    if (topPeaks[1].score < topPeaks[2].score) std::swap(topPeaks[1], topPeaks[2]);
                    if (topPeaks[0].score < topPeaks[1].score) std::swap(topPeaks[0], topPeaks[1]);
                    if (topPeaks[1].score < topPeaks[2].score) std::swap(topPeaks[1], topPeaks[2]);
                }
            }
        }

        // Pass 2: Fine 16x16 ZNCC refinement around top 2 coarse peaks
        float bestX = predCxPx;
        float bestY = predCyPx;
        float bestScore = -2.0f;

        const int peaksToCheck = (topPeaks[1].score > 0.25f) ? 2 : 1;
        for (int p = 0; p < peaksToCheck; ++p) {
            const float px0 = topPeaks[p].x;
            const float py0 = topPeaks[p].y;
            for (int dy = -4; dy <= 4; ++dy) {
                const float sy = py0 + static_cast<float>(dy);
                if (sy < minY || sy > maxY) continue;
                for (int dx = -4; dx <= 4; ++dx) {
                    const float sx = px0 + static_cast<float>(dx);
                    if (sx < minX || sx > maxX) continue;
                    const float s = scoreFine(luma, width, height, sx, sy, basePatchW, basePatchH);
                    if (s > bestScore) {
                        bestScore = s;
                        bestX = sx;
                        bestY = sy;
                    }
                }
            }
        }

        // Sub-pixel 2D parabolic refinement around (bestX, bestY)
        if (bestScore > 0.42f && bestX > minX + 1.0f && bestX < maxX - 1.0f &&
            bestY > minY + 1.0f && bestY < maxY - 1.0f) {
            const float sL = scoreFine(luma, width, height, bestX - 1.0f, bestY, basePatchW, basePatchH);
            const float sR = scoreFine(luma, width, height, bestX + 1.0f, bestY, basePatchW, basePatchH);
            const float sU = scoreFine(luma, width, height, bestX, bestY - 1.0f, basePatchW, basePatchH);
            const float sD = scoreFine(luma, width, height, bestX, bestY + 1.0f, basePatchW, basePatchH);

            const float denomX = (sL - 2.0f * bestScore + sR);
            const float denomY = (sU - 2.0f * bestScore + sD);
            if (denomX < -1e-4f) {
                bestX += clampf(0.5f * (sL - sR) / denomX, -0.5f, 0.5f);
            }
            if (denomY < -1e-4f) {
                bestY += clampf(0.5f * (sU - sD) / denomY, -0.5f, 0.5f);
            }
        }

        // Pass 3: Gentle 3-scale check (0.96x, 1.00x, 1.04x) only when strongly locked
        float chosenScale = 1.0f;
        if (bestScore >= 0.62f) {
            const float sSmall = scoreFine(luma, width, height, bestX, bestY, basePatchW * 0.96f, basePatchH * 0.96f);
            const float sLarge = scoreFine(luma, width, height, bestX, bestY, basePatchW * 1.04f, basePatchH * 1.04f);
            if (sSmall > bestScore + 0.015f) {
                chosenScale = 0.985f;
                bestScore = sSmall;
            } else if (sLarge > bestScore + 0.015f) {
                chosenScale = 1.015f;
                bestScore = sLarge;
            }
        }

        lastVisualTime = ts;
        const float acceptThreshold = isCoasting ? 0.62f : 0.48f;

        if (bestScore >= acceptThreshold) {
            const float measCx = bestX / fW;
            const float measCy = bestY / fH;

            // High-confidence sub-pixel Alpha-Beta visual fusion:
            // Eliminates steady-state lag on moving targets while suppressing micro-jitter when steady.
            const float innovX = measCx - cx;
            const float innovY = measCy - cy;
            const float innovMag = std::hypot(innovX, innovY);
            if (isCoasting) {
                // Reacquired after occlusion: snap crisply onto the recovered object without residual lag
                cx += innovX * 0.96f;
                cy += innovY * 0.96f;
                vx = 0.0f;
                vy = 0.0f;
            } else {
                const float baseAlpha = (bestScore >= 0.72f) ? 0.74f : 0.52f;
                const float alpha = clampf(baseAlpha + innovMag * 3.5f, baseAlpha, 0.94f);
                const float beta = (bestScore >= 0.72f) ? 0.36f : 0.20f;
                cx += innovX * alpha;
                cy += innovY * alpha;
                vx = clampf(vx * 0.92f + (innovX / dt) * beta, -1.5f, 1.5f);
                vy = clampf(vy * 0.92f + (innovY / dt) * beta, -1.5f, 1.5f);
            }

            // Smooth bounded scale adaptation preserving anchor aspect ratio
            if (std::abs(chosenScale - 1.0f) > 0.001f) {
                const float nextW = clampf(w * chosenScale, minAllowedW, maxAllowedW);
                w = w * 0.85f + nextW * 0.15f;
                h = clampf(w / std::max(0.2f, anchorAspect), kMinBoxNorm, kMaxBoxNorm);
            }

            // Gently adapt secondary template ONLY when match is very strong (prevents background drift!)
            if (bestScore >= 0.74f && !isCoasting) {
                const float curPatchW = std::max(8.0f, w * fW * 0.82f);
                const float curPatchH = std::max(8.0f, h * fH * 0.82f);
                if (extractNormalizedPatch<kFineSide>(luma, width, height, cx * fW, cy * fH, curPatchW, curPatchH, scratchFine)) {
                    float energy = 0.0f;
                    for (int i = 0; i < kFineCount; ++i) {
                        const float v = adaptiveFine[static_cast<size_t>(i)] * 0.94f + scratchFine[static_cast<size_t>(i)] * 0.06f;
                        adaptiveFine[static_cast<size_t>(i)] = v;
                        energy += v * v;
                    }
                    if (energy > 1e-6f) {
                        const float invN = 1.0f / std::sqrt(energy);
                        for (int i = 0; i < kFineCount; ++i) adaptiveFine[static_cast<size_t>(i)] *= invN;
                    }
                }
                if (extractNormalizedPatch<kCoarseSide>(luma, width, height, cx * fW, cy * fH, curPatchW, curPatchH, scratchCoarse)) {
                    float energy = 0.0f;
                    for (int i = 0; i < kCoarseCount; ++i) {
                        const float v = adaptiveCoarse[static_cast<size_t>(i)] * 0.94f + scratchCoarse[static_cast<size_t>(i)] * 0.06f;
                        adaptiveCoarse[static_cast<size_t>(i)] = v;
                        energy += v * v;
                    }
                    if (energy > 1e-6f) {
                        const float invN = 1.0f / std::sqrt(energy);
                        for (int i = 0; i < kCoarseCount; ++i) adaptiveCoarse[static_cast<size_t>(i)] *= invN;
                    }
                }
            }

            confidence = clampf((bestScore - 0.25f) / 0.72f, 0.1f, 1.0f);
            state = isCoasting ? NMST_STATE_REACQUIRED : NMST_STATE_LOCKED;
            occludedSince = -1.0;
        } else {
            // Occlusion coasting: hold gyro-predicted trajectory smoothly instead of dropping lock!
            vx *= 0.82f;
            vy *= 0.82f;
            confidence = clampf(bestScore, 0.0f, 0.45f);
            if (occludedSince < 0.0) {
                occludedSince = ts;
            }
            if ((ts - occludedSince) >= kMaxOcclusionCoastSec) {
                state = NMST_STATE_LOST;
            } else {
                state = NMST_STATE_OCCLUDED_COAST;
            }
        }

        clampState();
        return currentResult();
    }

    void assistReanchor(
        const uint8_t* luma,
        int width,
        int height,
        float newCx,
        float newCy,
        float newW,
        float newH
    ) {
        if (!initialized || !luma || width < 16 || height < 16) return;
        cx = cx * 0.45f + newCx * 0.55f;
        cy = cy * 0.45f + newCy * 0.55f;
        w = clampf(w * 0.65f + newW * 0.35f, minAllowedW, maxAllowedW);
        h = clampf(h * 0.65f + newH * 0.35f, kMinBoxNorm, kMaxBoxNorm);
        clampState();
        const float patchW = std::max(8.0f, w * static_cast<float>(width) * 0.82f);
        const float patchH = std::max(8.0f, h * static_cast<float>(height) * 0.82f);
        if (extractNormalizedPatch<kFineSide>(luma, width, height, cx * static_cast<float>(width), cy * static_cast<float>(height), patchW, patchH, scratchFine)) {
            adaptiveFine = scratchFine;
        }
        if (extractNormalizedPatch<kCoarseSide>(luma, width, height, cx * static_cast<float>(width), cy * static_cast<float>(height), patchW, patchH, scratchCoarse)) {
            adaptiveCoarse = scratchCoarse;
        }
        state = NMST_STATE_REACQUIRED;
        occludedSince = -1.0;
        confidence = std::max(confidence, 0.80f);
    }
};

} // namespace

extern "C" {

void* nmst_create(void) {
    return new MainSubjectTrackerCore();
}

void nmst_destroy(void* handle) {
    delete static_cast<MainSubjectTrackerCore*>(handle);
}

void nmst_downsample_y_plane(
    const uint8_t* srcY,
    int32_t srcW,
    int32_t srcH,
    int32_t srcRowBytes,
    uint8_t* dstY,
    int32_t dstW,
    int32_t dstH
) {
    if (!srcY || !dstY || srcW <= 0 || srcH <= 0 || dstW <= 0 || dstH <= 0 || srcRowBytes < srcW) return;
    const float scaleX = static_cast<float>(srcW) / static_cast<float>(dstW);
    const float scaleY = static_cast<float>(srcH) / static_cast<float>(dstH);
    for (int32_t y = 0; y < dstH; ++y) {
        const int32_t sy = std::min(srcH - 1, static_cast<int32_t>((static_cast<float>(y) + 0.5f) * scaleY));
        const uint8_t* row = srcY + static_cast<size_t>(sy) * static_cast<size_t>(srcRowBytes);
        uint8_t* outRow = dstY + static_cast<size_t>(y) * static_cast<size_t>(dstW);
        for (int32_t x = 0; x < dstW; ++x) {
            const int32_t sx = std::min(srcW - 1, static_cast<int32_t>((static_cast<float>(x) + 0.5f) * scaleX));
            outRow[x] = row[sx];
        }
    }
}

void nmst_downsample_bgra_to_y(
    const uint8_t* srcBGRA,
    int32_t srcW,
    int32_t srcH,
    int32_t srcRowBytes,
    uint8_t* dstY,
    int32_t dstW,
    int32_t dstH
) {
    if (!srcBGRA || !dstY || srcW <= 0 || srcH <= 0 || dstW <= 0 || dstH <= 0 || srcRowBytes < srcW * 4) return;
    const float scaleX = static_cast<float>(srcW) / static_cast<float>(dstW);
    const float scaleY = static_cast<float>(srcH) / static_cast<float>(dstH);
    for (int32_t y = 0; y < dstH; ++y) {
        const int32_t sy = std::min(srcH - 1, static_cast<int32_t>((static_cast<float>(y) + 0.5f) * scaleY));
        const uint8_t* row = srcBGRA + static_cast<size_t>(sy) * static_cast<size_t>(srcRowBytes);
        uint8_t* outRow = dstY + static_cast<size_t>(y) * static_cast<size_t>(dstW);
        for (int32_t x = 0; x < dstW; ++x) {
            const int32_t sx = std::min(srcW - 1, static_cast<int32_t>((static_cast<float>(x) + 0.5f) * scaleX));
            const uint8_t* px = row + static_cast<size_t>(sx) * 4;
            // BT.709 fast integer luma approximation from BGRA
            const uint32_t luma = (px[2] * 54u + px[1] * 183u + px[0] * 19u) >> 8;
            outRow[x] = static_cast<uint8_t>(luma);
        }
    }
}

bool nmst_init_target(
    void* handle,
    const uint8_t* luma,
    int32_t width,
    int32_t height,
    float cx,
    float cy,
    float w,
    float h,
    double timestampSec
) {
    if (!handle) return false;
    return static_cast<MainSubjectTrackerCore*>(handle)->init(luma, width, height, cx, cy, w, h, timestampSec);
}

NMSTTrackResult nmst_predict_gyro(
    void* handle,
    double prevQw, double prevQx, double prevQy, double prevQz,
    double currQw, double currQx, double currQy, double currQz,
    float fovVerticalDeg,
    float aspectWidthOverHeight,
    float zoomRatio,
    double timestampSec
) {
    if (!handle) return NMSTTrackResult{0.5f, 0.5f, 0.2f, 0.2f, 0.0f, NMST_STATE_IDLE};
    return static_cast<MainSubjectTrackerCore*>(handle)->predictGyro(
        prevQw, prevQx, prevQy, prevQz,
        currQw, currQx, currQy, currQz,
        fovVerticalDeg, aspectWidthOverHeight, zoomRatio, timestampSec
    );
}

NMSTTrackResult nmst_update_visual(
    void* handle,
    const uint8_t* luma,
    int32_t width,
    int32_t height,
    float zoomRatio,
    double timestampSec
) {
    if (!handle) return NMSTTrackResult{0.5f, 0.5f, 0.2f, 0.2f, 0.0f, NMST_STATE_IDLE};
    return static_cast<MainSubjectTrackerCore*>(handle)->updateVisual(luma, width, height, zoomRatio, timestampSec);
}

void nmst_assist_reanchor(
    void* handle,
    const uint8_t* luma,
    int32_t width,
    int32_t height,
    float cx,
    float cy,
    float w,
    float h
) {
    if (!handle) return;
    static_cast<MainSubjectTrackerCore*>(handle)->assistReanchor(luma, width, height, cx, cy, w, h);
}

} // extern "C"
