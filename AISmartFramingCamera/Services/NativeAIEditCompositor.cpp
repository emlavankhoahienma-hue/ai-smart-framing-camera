//
//  NativeAIEditCompositor.cpp
//  AISmartFramingCamera
//
//  5-Layer Surgical Masked AI Edit Registration & Multi-Band Pyramid Compositor (C++20).
//  Resilient against AI outputs that are resized, aspect-drifted, translated, slightly scaled,
//  exposure/color-shifted, over-smoothed, or accidentally painted outside the user's brush mask.
//
//  Compiles cleanly with: -std=gnu++20 -O3 -Wall -Wextra -Wshorten-64-to-32 -Werror.
//

#include "NativeAIEditCompositor.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <vector>

namespace {

constexpr int32_t kMinDim = 16;
constexpr int32_t kMaxDim = 16384;
constexpr int64_t kMaxCropPixels = 16000000LL; // 16 MP crop safety cap

inline float clampf(float v, float lo, float hi) noexcept {
    return (v < lo) ? lo : ((v > hi) ? hi : v);
}

inline int32_t clampi(int32_t v, int32_t lo, int32_t hi) noexcept {
    return (v < lo) ? lo : ((v > hi) ? hi : v);
}

inline uint8_t floatToByte(float v) noexcept {
    return static_cast<uint8_t>(clampf(v * 255.0f + 0.5f, 0.0f, 255.0f));
}

inline float bgraToLuma01(uint8_t b, uint8_t g, uint8_t r) noexcept {
    return (0.0722f * static_cast<float>(b) +
            0.7152f * static_cast<float>(g) +
            0.2126f * static_cast<float>(r)) * (1.0f / 255.0f);
}

inline float cubicW(float t) noexcept {
    const float a = std::fabs(t);
    if (a < 1.0f) return (1.5f * a - 2.5f) * a * a + 1.0f;
    if (a < 2.0f) return ((-0.5f * a + 2.5f) * a - 4.0f) * a + 2.0f;
    return 0.0f;
}

// Single-pass Catmull-Rom RGB sample from BGRA buffer at floating coordinates (fx, fy).
inline void sampleBGRACatmullRom(
    const uint8_t* bgra,
    int32_t w,
    int32_t h,
    int32_t stride,
    float fx,
    float fy,
    float& outR,
    float& outG,
    float& outB
) noexcept {
    const int32_t ix = static_cast<int32_t>(std::floor(fx));
    const int32_t iy = static_cast<int32_t>(std::floor(fy));
    const float tx = fx - static_cast<float>(ix);
    const float ty = fy - static_cast<float>(iy);

    float wx[4];
    float wy[4];
    for (int32_t k = 0; k < 4; ++k) {
        wx[k] = cubicW(tx - static_cast<float>(k - 1));
        wy[k] = cubicW(ty - static_cast<float>(k - 1));
    }

    float r = 0.0f, g = 0.0f, b = 0.0f;
    for (int32_t j = 0; j < 4; ++j) {
        const int32_t sy = clampi(iy + j - 1, 0, h - 1);
        const uint8_t* row = bgra + static_cast<std::size_t>(sy) * static_cast<std::size_t>(stride);
        float rr = 0.0f, gg = 0.0f, bb = 0.0f;
        for (int32_t i = 0; i < 4; ++i) {
            const int32_t sx = clampi(ix + i - 1, 0, w - 1);
            const int32_t p = sx * 4;
            const float wxi = wx[i];
            bb += static_cast<float>(row[p + 0]) * wxi;
            gg += static_cast<float>(row[p + 1]) * wxi;
            rr += static_cast<float>(row[p + 2]) * wxi;
        }
        const float wyj = wy[j];
        r += rr * wyj;
        g += gg * wyj;
        b += bb * wyj;
    }

    constexpr float inv255 = 1.0f / 255.0f;
    outR = clampf(r * inv255, 0.0f, 1.0f);
    outG = clampf(g * inv255, 0.0f, 1.0f);
    outB = clampf(b * inv255, 0.0f, 1.0f);
}

inline float sampleFloatBilinear(
    const float* grid,
    int32_t w,
    int32_t h,
    float fx,
    float fy
) noexcept {
    const float cx = clampf(fx, 0.0f, static_cast<float>(w - 1));
    const float cy = clampf(fy, 0.0f, static_cast<float>(h - 1));
    const int32_t x0 = static_cast<int32_t>(std::floor(cx));
    const int32_t y0 = static_cast<int32_t>(std::floor(cy));
    const int32_t x1 = std::min(x0 + 1, w - 1);
    const int32_t y1 = std::min(y0 + 1, h - 1);
    const float tx = cx - static_cast<float>(x0);
    const float ty = cy - static_cast<float>(y0);

    const float* r0 = grid + static_cast<std::size_t>(y0) * static_cast<std::size_t>(w);
    const float* r1 = grid + static_cast<std::size_t>(y1) * static_cast<std::size_t>(w);
    const float top = r0[x0] + (r0[x1] - r0[x0]) * tx;
    const float bot = r1[x0] + (r1[x1] - r1[x0]) * tx;
    return top + (bot - top) * ty;
}

// Fast separable box dilation of a binary [0/1] mask by radius `rad` (Chebyshev L-inf dilation).
void dilateBinaryMask(
    const uint8_t* src,
    uint8_t* dst,
    int32_t w,
    int32_t h,
    int32_t rad
) {
    const std::size_t total = static_cast<std::size_t>(w) * static_cast<std::size_t>(h);
    if (rad <= 0) {
        std::memcpy(dst, src, total);
        return;
    }
    std::vector<uint8_t> tmp(total, 0);
    for (int32_t y = 0; y < h; ++y) {
        const uint8_t* sRow = src + static_cast<std::size_t>(y) * static_cast<std::size_t>(w);
        uint8_t* tRow = tmp.data() + static_cast<std::size_t>(y) * static_cast<std::size_t>(w);
        int32_t running = 0;
        for (int32_t x = 0; x <= std::min(rad, w - 1); ++x) {
            running += (sRow[x] != 0) ? 1 : 0;
        }
        for (int32_t x = 0; x < w; ++x) {
            tRow[x] = (running > 0) ? 1 : 0;
            const int32_t outX = x - rad;
            const int32_t inX = x + rad + 1;
            if (outX >= 0 && sRow[outX] != 0) --running;
            if (inX < w && sRow[inX] != 0) ++running;
        }
    }
    for (int32_t x = 0; x < w; ++x) {
        int32_t running = 0;
        for (int32_t y = 0; y <= std::min(rad, h - 1); ++y) {
            running += (tmp[static_cast<std::size_t>(y) * static_cast<std::size_t>(w) + static_cast<std::size_t>(x)] != 0) ? 1 : 0;
        }
        for (int32_t y = 0; y < h; ++y) {
            dst[static_cast<std::size_t>(y) * static_cast<std::size_t>(w) + static_cast<std::size_t>(x)] = (running > 0) ? 1 : 0;
            const int32_t outY = y - rad;
            const int32_t inY = y + rad + 1;
            if (outY >= 0 && tmp[static_cast<std::size_t>(outY) * static_cast<std::size_t>(w) + static_cast<std::size_t>(x)] != 0) --running;
            if (inY < h && tmp[static_cast<std::size_t>(inY) * static_cast<std::size_t>(w) + static_cast<std::size_t>(x)] != 0) ++running;
        }
    }
}

// Fast separable box blur on a float plane (2 passes approximates smooth Gaussian feather).
void boxBlurFloat(
    const float* src,
    float* tmp,
    float* dst,
    int32_t w,
    int32_t h,
    int32_t rad
) noexcept {
    if (rad <= 0) {
        std::memcpy(dst, src, static_cast<std::size_t>(w) * static_cast<std::size_t>(h) * sizeof(float));
        return;
    }
    const float invWin = 1.0f / static_cast<float>(2 * rad + 1);
    for (int32_t y = 0; y < h; ++y) {
        const float* sRow = src + static_cast<std::size_t>(y) * static_cast<std::size_t>(w);
        float* tRow = tmp + static_cast<std::size_t>(y) * static_cast<std::size_t>(w);
        double acc = 0.0;
        for (int32_t k = -rad; k <= rad; ++k) {
            acc += static_cast<double>(sRow[clampi(k, 0, w - 1)]);
        }
        for (int32_t x = 0; x < w; ++x) {
            tRow[x] = static_cast<float>(acc) * invWin;
            acc -= static_cast<double>(sRow[clampi(x - rad, 0, w - 1)]);
            acc += static_cast<double>(sRow[clampi(x + rad + 1, 0, w - 1)]);
        }
    }
    for (int32_t x = 0; x < w; ++x) {
        double acc = 0.0;
        for (int32_t k = -rad; k <= rad; ++k) {
            acc += static_cast<double>(tmp[static_cast<std::size_t>(clampi(k, 0, h - 1)) * static_cast<std::size_t>(w) + static_cast<std::size_t>(x)]);
        }
        for (int32_t y = 0; y < h; ++y) {
            dst[static_cast<std::size_t>(y) * static_cast<std::size_t>(w) + static_cast<std::size_t>(x)] = static_cast<float>(acc) * invWin;
            acc -= static_cast<double>(tmp[static_cast<std::size_t>(clampi(y - rad, 0, h - 1)) * static_cast<std::size_t>(w) + static_cast<std::size_t>(x)]);
            acc += static_cast<double>(tmp[static_cast<std::size_t>(clampi(y + rad + 1, 0, h - 1)) * static_cast<std::size_t>(w) + static_cast<std::size_t>(x)]);
        }
    }
}

// Separable [1,4,6,4,1]/16 blur for Laplacian pyramid construction.
void pyrBlur5(const float* src, float* tmp, float* dst, int32_t w, int32_t h) noexcept {
    constexpr float k0 = 1.0f / 16.0f;
    constexpr float k1 = 4.0f / 16.0f;
    constexpr float k2 = 6.0f / 16.0f;
    for (int32_t y = 0; y < h; ++y) {
        const float* row = src + static_cast<std::size_t>(y) * static_cast<std::size_t>(w);
        float* out = tmp + static_cast<std::size_t>(y) * static_cast<std::size_t>(w);
        for (int32_t x = 0; x < w; ++x) {
            out[x] = k0 * (row[clampi(x - 2, 0, w - 1)] + row[clampi(x + 2, 0, w - 1)]) +
                     k1 * (row[clampi(x - 1, 0, w - 1)] + row[clampi(x + 1, 0, w - 1)]) +
                     k2 * row[x];
        }
    }
    for (int32_t y = 0; y < h; ++y) {
        const float* rm2 = tmp + static_cast<std::size_t>(clampi(y - 2, 0, h - 1)) * static_cast<std::size_t>(w);
        const float* rm1 = tmp + static_cast<std::size_t>(clampi(y - 1, 0, h - 1)) * static_cast<std::size_t>(w);
        const float* r0  = tmp + static_cast<std::size_t>(y) * static_cast<std::size_t>(w);
        const float* rp1 = tmp + static_cast<std::size_t>(clampi(y + 1, 0, h - 1)) * static_cast<std::size_t>(w);
        const float* rp2 = tmp + static_cast<std::size_t>(clampi(y + 2, 0, h - 1)) * static_cast<std::size_t>(w);
        float* out = dst + static_cast<std::size_t>(y) * static_cast<std::size_t>(w);
        for (int32_t x = 0; x < w; ++x) {
            out[x] = k0 * (rm2[x] + rp2[x]) + k1 * (rm1[x] + rp1[x]) + k2 * r0[x];
        }
    }
}

void pyrDownsample2x(const float* src, int32_t sw, int32_t sh, std::vector<float>& dst, int32_t& dw, int32_t& dh) {
    dw = std::max(1, (sw + 1) / 2);
    dh = std::max(1, (sh + 1) / 2);
    std::vector<float> tmp(static_cast<std::size_t>(sw) * static_cast<std::size_t>(sh));
    std::vector<float> blurred(static_cast<std::size_t>(sw) * static_cast<std::size_t>(sh));
    pyrBlur5(src, tmp.data(), blurred.data(), sw, sh);
    dst.resize(static_cast<std::size_t>(dw) * static_cast<std::size_t>(dh));
    for (int32_t y = 0; y < dh; ++y) {
        const int32_t sy = std::min(y * 2, sh - 1);
        const float* sRow = blurred.data() + static_cast<std::size_t>(sy) * static_cast<std::size_t>(sw);
        float* dRow = dst.data() + static_cast<std::size_t>(y) * static_cast<std::size_t>(dw);
        for (int32_t x = 0; x < dw; ++x) {
            dRow[x] = sRow[std::min(x * 2, sw - 1)];
        }
    }
}

void pyrUpsampleTo(const float* src, int32_t sw, int32_t sh, float* dst, int32_t dw, int32_t dh) noexcept {
    const float sxScale = static_cast<float>(sw) / static_cast<float>(std::max(1, dw));
    const float syScale = static_cast<float>(sh) / static_cast<float>(std::max(1, dh));
    for (int32_t y = 0; y < dh; ++y) {
        const float fy = (static_cast<float>(y) + 0.5f) * syScale - 0.5f;
        float* dRow = dst + static_cast<std::size_t>(y) * static_cast<std::size_t>(dw);
        for (int32_t x = 0; x < dw; ++x) {
            const float fx = (static_cast<float>(x) + 0.5f) * sxScale - 0.5f;
            dRow[x] = sampleFloatBilinear(src, sw, sh, fx, fy);
        }
    }
}

// Evaluates Zero-Mean Normalized Cross-Correlation (ZNCC) on unmasked outer ring pixels
// where `ai` is warped by `(dx, dy, sx, sy)` centered around `(w/2, h/2)`.
// Note: mapping from orig pixel `(x, y)` to AI pixel is:
//   ax = (x - cx) * sx + cx + dx
//   ay = (y - cy) * sy + cy + dy
float evalRingZNCC(
    const float* origLuma,
    const float* aiLuma,
    const uint8_t* ringMask,
    int32_t w,
    int32_t h,
    float dx,
    float dy,
    float sx,
    float sy,
    int32_t strideStep
) noexcept {
    const float cx = static_cast<float>(w) * 0.5f;
    const float cy = static_cast<float>(h) * 0.5f;
    const float maxX = static_cast<float>(w - 1);
    const float maxY = static_cast<float>(h - 1);

    double sumO = 0.0, sumA = 0.0;
    double sumOO = 0.0, sumAA = 0.0, sumOA = 0.0;
    int64_t count = 0;

    for (int32_t y = 0; y < h; y += strideStep) {
        const float ay = (static_cast<float>(y) - cy) * sy + cy + dy;
        if (ay < 0.0f || ay > maxY) continue;
        const std::size_t rowOff = static_cast<std::size_t>(y) * static_cast<std::size_t>(w);
        for (int32_t x = 0; x < w; x += strideStep) {
            if (ringMask[rowOff + static_cast<std::size_t>(x)] == 0) continue;
            const float ax = (static_cast<float>(x) - cx) * sx + cx + dx;
            if (ax < 0.0f || ax > maxX) continue;

            const double o = static_cast<double>(origLuma[rowOff + static_cast<std::size_t>(x)]);
            const double a = static_cast<double>(sampleFloatBilinear(aiLuma, w, h, ax, ay));
            sumO += o;
            sumA += a;
            sumOO += o * o;
            sumAA += a * a;
            sumOA += o * a;
            ++count;
        }
    }

    if (count < 32) {
        return -1.0f;
    }
    const double invN = 1.0 / static_cast<double>(count);
    const double meanO = sumO * invN;
    const double meanA = sumA * invN;
    const double varO = std::max(0.0, sumOO * invN - meanO * meanO);
    const double varA = std::max(0.0, sumAA * invN - meanA * meanA);
    const double denom = std::sqrt(varO * varA);
    if (varO < 1e-5 && varA < 1e-5) {
        // Both original and AI outer rings are genuinely uniform (e.g. clear sky) -> score by luminance agreement
        const double meanDiff = std::fabs(meanO - meanA);
        return static_cast<float>(clampf(static_cast<float>(1.0 - meanDiff * 3.0), -1.0f, 1.0f));
    }
    if (denom < 1e-6) {
        // One side has structure while the other is flat (e.g. blank error output) -> reject!
        return 0.0f;
    }
    const double cov = sumOA * invN - meanO * meanA;
    return static_cast<float>(clampf(static_cast<float>(cov / denom), -1.0f, 1.0f));
}

// Fast deterministic integer hash -> Gaussian-like noise in [-1, 1] for authentic sensor grain transfer.
inline float fastGrainNoise(int32_t x, int32_t y) noexcept {
    uint32_t h1 = static_cast<uint32_t>(x) * 374761393u + static_cast<uint32_t>(y) * 668265263u + 1442695041u;
    h1 = (h1 ^ (h1 >> 13)) * 1274126177u;
    h1 ^= (h1 >> 16);
    uint32_t h2 = static_cast<uint32_t>(x) * 2246822519u + static_cast<uint32_t>(y) * 3266489917u + 374761393u;
    h2 = (h2 ^ (h2 >> 13)) * 1274126177u;
    h2 ^= (h2 >> 16);
    // Sum of 2 uniforms -> triangular approx of Gaussian with zero mean
    const float u1 = static_cast<float>(h1 & 0xFFFFu) * (1.0f / 65535.0f);
    const float u2 = static_cast<float>(h2 & 0xFFFFu) * (1.0f / 65535.0f);
    return (u1 + u2) - 1.0f;
}

// 4-Level Multi-Band Laplacian Pyramid Blend for one float channel.
void laplacianPyramidBlendChannel(
    const float* origC,
    const float* aiC,
    const float* maskF,
    float* outC,
    int32_t w,
    int32_t h
) {
    constexpr int32_t kLevels = 4;
    std::vector<float> gOrig[kLevels];
    std::vector<float> gAI[kLevels];
    std::vector<float> gMask[kLevels];
    int32_t lw[kLevels];
    int32_t lh[kLevels];

    const std::size_t n0 = static_cast<std::size_t>(w) * static_cast<std::size_t>(h);
    lw[0] = w;
    lh[0] = h;
    gOrig[0].assign(origC, origC + n0);
    gAI[0].assign(aiC, aiC + n0);
    gMask[0].assign(maskF, maskF + n0);

    int32_t actualLevels = 1;
    for (int32_t l = 1; l < kLevels; ++l) {
        if (lw[l - 1] < 16 || lh[l - 1] < 16) break;
        pyrDownsample2x(gOrig[l - 1].data(), lw[l - 1], lh[l - 1], gOrig[l], lw[l], lh[l]);
        int32_t dummyW = 0, dummyH = 0;
        pyrDownsample2x(gAI[l - 1].data(), lw[l - 1], lh[l - 1], gAI[l], dummyW, dummyH);
        pyrDownsample2x(gMask[l - 1].data(), lw[l - 1], lh[l - 1], gMask[l], dummyW, dummyH);
        ++actualLevels;
    }

    // Build blended Laplacian bands from coarsest base upward
    const int32_t top = actualLevels - 1;
    std::vector<float> current(gOrig[top].size());
    for (std::size_t i = 0; i < current.size(); ++i) {
        const float m = clampf(gMask[top][i], 0.0f, 1.0f);
        current[i] = gOrig[top][i] * (1.0f - m) + gAI[top][i] * m;
    }

    for (int32_t l = top - 1; l >= 0; --l) {
        const std::size_t nl = static_cast<std::size_t>(lw[l]) * static_cast<std::size_t>(lh[l]);
        std::vector<float> upCur(nl);
        std::vector<float> upOrig(nl);
        std::vector<float> upAI(nl);

        pyrUpsampleTo(current.data(), lw[l + 1], lh[l + 1], upCur.data(), lw[l], lh[l]);
        pyrUpsampleTo(gOrig[l + 1].data(), lw[l + 1], lh[l + 1], upOrig.data(), lw[l], lh[l]);
        pyrUpsampleTo(gAI[l + 1].data(), lw[l + 1], lh[l + 1], upAI.data(), lw[l], lh[l]);

        std::vector<float> nextLevel(nl);
        for (std::size_t i = 0; i < nl; ++i) {
            const float lapOrig = gOrig[l][i] - upOrig[i];
            const float lapAI = gAI[l][i] - upAI[i];
            const float m = clampf(gMask[l][i], 0.0f, 1.0f);
            nextLevel[i] = upCur[i] + lapOrig * (1.0f - m) + lapAI * m;
        }
        current.swap(nextLevel);
    }

    for (std::size_t i = 0; i < n0; ++i) {
        outC[i] = clampf(current[i], 0.0f, 1.0f);
    }
}

} // namespace

extern "C" {

int32_t naec_compute_smart_crop(
    const uint8_t* maskAlpha,
    int32_t imgWidth,
    int32_t imgHeight,
    int32_t maskStride,
    int32_t maxAISide,
    NAECSmartCropPlan* outPlan
) {
    if (!maskAlpha || !outPlan ||
        imgWidth < kMinDim || imgHeight < kMinDim ||
        imgWidth > kMaxDim || imgHeight > kMaxDim ||
        maskStride < imgWidth) {
        return 0;
    }

    int32_t minX = imgWidth;
    int32_t minY = imgHeight;
    int32_t maxX = -1;
    int32_t maxY = -1;
    int64_t maskPixels = 0;
    double sumX = 0.0;
    double sumY = 0.0;

    for (int32_t y = 0; y < imgHeight; ++y) {
        const uint8_t* row = maskAlpha + static_cast<std::size_t>(y) * static_cast<std::size_t>(maskStride);
        for (int32_t x = 0; x < imgWidth; ++x) {
            if (row[x] > 8u) {
                if (x < minX) minX = x;
                if (x > maxX) maxX = x;
                if (y < minY) minY = y;
                if (y > maxY) maxY = y;
                sumX += static_cast<double>(x);
                sumY += static_cast<double>(y);
                ++maskPixels;
            }
        }
    }

    if (maskPixels < 8 || maxX < minX || maxY < minY) {
        return 0;
    }

    const int32_t maskW = maxX - minX + 1;
    const int32_t maskH = maxY - minY + 1;
    const float maskCenterX = static_cast<float>(sumX / static_cast<double>(maskPixels));
    const float maskCenterY = static_cast<float>(sumY / static_cast<double>(maskPixels));

    // Context Halo: 45% of brush span on each side (at least 96px or 10% of image) so AI sees full
    // ambient lighting, shadows, perspective lines, and enough unmasked ring for sub-pixel alignment!
    const int32_t haloX = std::max(static_cast<int32_t>(std::round(static_cast<float>(std::max(maskW, maskH)) * 0.48f)),
                                   std::max(96, imgWidth / 10));
    const int32_t haloY = std::max(static_cast<int32_t>(std::round(static_cast<float>(std::max(maskW, maskH)) * 0.48f)),
                                   std::max(96, imgHeight / 10));

    int32_t x0 = clampi(minX - haloX, 0, imgWidth - 1);
    int32_t y0 = clampi(minY - haloY, 0, imgHeight - 1);
    int32_t x1 = clampi(maxX + haloX + 1, x0 + 1, imgWidth);
    int32_t y1 = clampi(maxY + haloY + 1, y0 + 1, imgHeight);

    int32_t cw = x1 - x0;
    int32_t ch = y1 - y0;

    // Snap crop aspect ratio toward closest clean AI aspect ratio (1:1, 3:4, 4:3, 2:3, 3:2) by expanding
    // the shorter dimension cleanly within image bounds (never shrinking or cutting off mask!).
    const float ratios[5] = { 1.0f, 0.75f, 4.0f / 3.0f, 2.0f / 3.0f, 1.5f };
    const float curRatio = static_cast<float>(cw) / static_cast<float>(std::max(1, ch));
    float bestRatio = ratios[0];
    float bestDiff = std::fabs(curRatio - ratios[0]);
    for (int32_t i = 1; i < 5; ++i) {
        const float d = std::fabs(curRatio - ratios[i]);
        if (d < bestDiff) {
            bestDiff = d;
            bestRatio = ratios[i];
        }
    }

    int32_t targetW = cw;
    int32_t targetH = ch;
    if (curRatio < bestRatio) {
        targetW = std::min(imgWidth, static_cast<int32_t>(std::round(static_cast<float>(ch) * bestRatio)));
    } else {
        targetH = std::min(imgHeight, static_cast<int32_t>(std::round(static_cast<float>(cw) / bestRatio)));
    }

    const int32_t cx = (x0 + x1) / 2;
    const int32_t cy = (y0 + y1) / 2;
    x0 = clampi(cx - targetW / 2, 0, std::max(0, imgWidth - targetW));
    y0 = clampi(cy - targetH / 2, 0, std::max(0, imgHeight - targetH));
    cw = std::min(targetW, imgWidth - x0);
    ch = std::min(targetH, imgHeight - y0);

    // Ensure final crop strictly contains original mask bbox
    if (x0 > minX) {
        cw += (x0 - minX);
        x0 = minX;
    }
    if (x0 + cw <= maxX) {
        cw = std::min(imgWidth - x0, maxX - x0 + 1);
    }
    if (y0 > minY) {
        ch += (y0 - minY);
        y0 = minY;
    }
    if (y0 + ch <= maxY) {
        ch = std::min(imgHeight - y0, maxY - y0 + 1);
    }

    // Compute clean AI send size: multiple of 64 within [512, clampedMaxSide]
    const int32_t clampedMax = clampi(maxAISide > 0 ? maxAISide : 1024, 512, 1024);
    const int32_t longest = std::max(cw, ch);
    const float sendScale = static_cast<float>(clampi(longest, 512, clampedMax)) / static_cast<float>(std::max(1, longest));
    auto snap64 = [&](float v) noexcept -> int32_t {
        const int32_t rounded = static_cast<int32_t>(std::round(v / 64.0f)) * 64;
        return clampi(rounded, 384, clampedMax);
    };

    outPlan->cropX = x0;
    outPlan->cropY = y0;
    outPlan->cropW = cw;
    outPlan->cropH = ch;
    outPlan->sendW = snap64(static_cast<float>(cw) * sendScale);
    outPlan->sendH = snap64(static_cast<float>(ch) * sendScale);
    outPlan->maskCoverageFrac = static_cast<float>(static_cast<double>(maskPixels) / static_cast<double>(std::max<int64_t>(1, static_cast<int64_t>(cw) * static_cast<int64_t>(ch))));
    outPlan->maskCenterNormX = clampf(maskCenterX / static_cast<float>(imgWidth), 0.0f, 1.0f);
    outPlan->maskCenterNormY = clampf(maskCenterY / static_cast<float>(imgHeight), 0.0f, 1.0f);
    return 1;
}

int32_t naec_align_and_composite_patch_bgra(
    const uint8_t* origCropBGRA,
    int32_t cropWidth,
    int32_t cropHeight,
    int32_t origStride,
    const uint8_t* maskAlpha,
    int32_t maskStride,
    const uint8_t* aiResultBGRA,
    int32_t aiWidth,
    int32_t aiHeight,
    int32_t aiStride,
    const NAECCompositeParams* params,
    uint8_t* dstCropBGRA,
    int32_t dstStride,
    NAECDiagnostics* outDiag
) {
    const auto t0 = std::chrono::steady_clock::now();

    if (!origCropBGRA || !maskAlpha || !aiResultBGRA || !dstCropBGRA ||
        cropWidth < kMinDim || cropHeight < kMinDim ||
        aiWidth < kMinDim || aiHeight < kMinDim ||
        origStride < cropWidth * 4 || maskStride < cropWidth ||
        aiStride < aiWidth * 4 || dstStride < cropWidth * 4) {
        return 0;
    }

    const int64_t totalPx64 = static_cast<int64_t>(cropWidth) * static_cast<int64_t>(cropHeight);
    if (totalPx64 <= 0 || totalPx64 > kMaxCropPixels) {
        return 0;
    }
    const std::size_t totalPx = static_cast<std::size_t>(totalPx64);

    // Handle aliasing cleanly if caller passed dstCropBGRA == origCropBGRA
    std::vector<uint8_t> origCopy;
    const uint8_t* safeOrig = origCropBGRA;
    int32_t safeOrigStride = origStride;
    if (dstCropBGRA == origCropBGRA) {
        const std::size_t rowBytes = static_cast<std::size_t>(cropWidth) * 4u;
        origCopy.resize(rowBytes * static_cast<std::size_t>(cropHeight));
        for (int32_t y = 0; y < cropHeight; ++y) {
            std::memcpy(
                origCopy.data() + static_cast<std::size_t>(y) * rowBytes,
                origCropBGRA + static_cast<std::size_t>(y) * static_cast<std::size_t>(origStride),
                rowBytes
            );
        }
        safeOrig = origCopy.data();
        safeOrigStride = cropWidth * 4;
    }

    NAECCompositeParams cfg{};
    if (params) {
        cfg = *params;
    } else {
        cfg.minRingNCC = 0.42f;
        cfg.maxShiftFrac = 0.08f;
        cfg.maxScaleDeviation = 0.12f;
        cfg.featherRadiusPx = 0;
        cfg.enableAlignment = 1;
        cfg.enableColorMatch = 1;
        cfg.enableGrainMatch = 1;
        cfg.isEraseMode = 0;
    }

    const float minRingNCC = clampf(cfg.minRingNCC, 0.10f, 0.90f);
    const float maxShiftFrac = clampf(cfg.maxShiftFrac, 0.01f, 0.15f);
    const float maxScaleDev = clampf(cfg.maxScaleDeviation, 0.01f, 0.20f);
    const int32_t minSide = std::min(cropWidth, cropHeight);
    const int32_t featherR = (cfg.featherRadiusPx > 0)
        ? clampi(cfg.featherRadiusPx, 2, 32)
        : clampi(minSide / 48, 5, 18);

    // Build binary core mask + dilated guard mask so Unmasked Context Ring stays strictly away from edited pixels
    std::vector<uint8_t> binMask(totalPx, 0);
    for (int32_t y = 0; y < cropHeight; ++y) {
        const uint8_t* mRow = maskAlpha + static_cast<std::size_t>(y) * static_cast<std::size_t>(maskStride);
        uint8_t* bRow = binMask.data() + static_cast<std::size_t>(y) * static_cast<std::size_t>(cropWidth);
        for (int32_t x = 0; x < cropWidth; ++x) {
            bRow[x] = (mRow[x] > 12u) ? 1 : 0;
        }
    }

    const int32_t guardPad = clampi(minSide / 64, 4, 14);
    std::vector<uint8_t> guardMask(totalPx, 0);
    dilateBinaryMask(binMask.data(), guardMask.data(), cropWidth, cropHeight, guardPad);

    // Layer 2: Multi-Scale Coarse-to-Fine Sub-Pixel Geometric Alignment on Unmasked Context Ring
    float bestDX = 0.0f; // in full crop pixel coordinates
    float bestDY = 0.0f;
    float bestSX = 1.0f;
    float bestSY = 1.0f;
    float finalRingNCC = 1.0f;

    // Build compact registration grid (max side 256px) for fast, rock-solid ZNCC optimization (< 8ms!)
    const int32_t regMaxSide = 256;
    const int32_t longestCrop = std::max(cropWidth, cropHeight);
    const float regScale = (longestCrop > regMaxSide)
        ? (static_cast<float>(regMaxSide) / static_cast<float>(longestCrop))
        : 1.0f;
    const int32_t rw = std::max(16, static_cast<int32_t>(std::round(static_cast<float>(cropWidth) * regScale)));
    const int32_t rh = std::max(16, static_cast<int32_t>(std::round(static_cast<float>(cropHeight) * regScale)));
    const std::size_t rCount = static_cast<std::size_t>(rw) * static_cast<std::size_t>(rh);

    std::vector<float> regOrig(rCount);
    std::vector<float> regAI(rCount);
    std::vector<uint8_t> regRing(rCount, 0);
    int64_t regRingPixels = 0;

    for (int32_t y = 0; y < rh; ++y) {
        const int32_t oy = clampi(static_cast<int32_t>(std::floor((static_cast<float>(y) + 0.5f) * static_cast<float>(cropHeight) / static_cast<float>(rh))), 0, cropHeight - 1);
        const int32_t ay = clampi(static_cast<int32_t>(std::floor((static_cast<float>(y) + 0.5f) * static_cast<float>(aiHeight) / static_cast<float>(rh))), 0, aiHeight - 1);
        const uint8_t* oRow = safeOrig + static_cast<std::size_t>(oy) * static_cast<std::size_t>(safeOrigStride);
        const uint8_t* aRow = aiResultBGRA + static_cast<std::size_t>(ay) * static_cast<std::size_t>(aiStride);
        const uint8_t* gRow = guardMask.data() + static_cast<std::size_t>(oy) * static_cast<std::size_t>(cropWidth);

        for (int32_t x = 0; x < rw; ++x) {
            const int32_t ox = clampi(static_cast<int32_t>(std::floor((static_cast<float>(x) + 0.5f) * static_cast<float>(cropWidth) / static_cast<float>(rw))), 0, cropWidth - 1);
            const int32_t ax = clampi(static_cast<int32_t>(std::floor((static_cast<float>(x) + 0.5f) * static_cast<float>(aiWidth) / static_cast<float>(rw))), 0, aiWidth - 1);
            const std::size_t idx = static_cast<std::size_t>(y) * static_cast<std::size_t>(rw) + static_cast<std::size_t>(x);
            const int32_t op = ox * 4;
            const int32_t ap = ax * 4;
            regOrig[idx] = bgraToLuma01(oRow[op], oRow[op + 1], oRow[op + 2]);
            regAI[idx] = bgraToLuma01(aRow[ap], aRow[ap + 1], aRow[ap + 2]);
            if (gRow[ox] == 0) {
                regRing[idx] = 1;
                ++regRingPixels;
            }
        }
    }

    if (regRingPixels >= 64) {
        float curDX = 0.0f;
        float curDY = 0.0f;
        float curSX = 1.0f;
        float curSY = 1.0f;
        float bestScore = evalRingZNCC(regOrig.data(), regAI.data(), regRing.data(), rw, rh, 0.0f, 0.0f, 1.0f, 1.0f, 2);

        if (cfg.enableAlignment != 0) {
            // Coarse grid search over shift & isotropic scale (handles AI zoom/shift drift up to +/-8% & +/-12%!)
            const int32_t maxShiftReg = std::max(2, static_cast<int32_t>(std::round(static_cast<float>(std::max(rw, rh)) * maxShiftFrac)));
            const int32_t coarseStep = std::max(1, maxShiftReg / 6);
            const float scales[5] = {
                1.0f,
                1.0f - maxScaleDev * 0.45f,
                1.0f + maxScaleDev * 0.45f,
                1.0f - maxScaleDev * 0.90f,
                1.0f + maxScaleDev * 0.90f
            };

            for (float s : scales) {
                for (int32_t sy = -maxShiftReg; sy <= maxShiftReg; sy += coarseStep) {
                    for (int32_t sx = -maxShiftReg; sx <= maxShiftReg; sx += coarseStep) {
                        const float score = evalRingZNCC(
                            regOrig.data(), regAI.data(), regRing.data(),
                            rw, rh, static_cast<float>(sx), static_cast<float>(sy), s, s, 3
                        );
                        if (score > bestScore + 0.002f) {
                            bestScore = score;
                            curDX = static_cast<float>(sx);
                            curDY = static_cast<float>(sy);
                            curSX = s;
                            curSY = s;
                        }
                    }
                }
            }

            // Re-evaluate best coarse candidate at full registration density (stride=1)
            bestScore = evalRingZNCC(regOrig.data(), regAI.data(), regRing.data(), rw, rh, curDX, curDY, curSX, curSY, 1);

            // Fine coordinate pattern search down to sub-pixel (0.15 reg-px) and anisotropic scale (0.002)
            float stepXY = static_cast<float>(std::max(1, coarseStep));
            float stepScale = maxScaleDev * 0.25f;
            for (int32_t level = 0; level < 5; ++level) {
                bool improved = true;
                int32_t guardIter = 0;
                while (improved && guardIter < 12) {
                    improved = false;
                    ++guardIter;

                    // Refine dx, dy
                    const float dxs[4] = { stepXY, -stepXY, 0.0f, 0.0f };
                    const float dys[4] = { 0.0f, 0.0f, stepXY, -stepXY };
                    for (int32_t k = 0; k < 4; ++k) {
                        const float ndx = clampf(curDX + dxs[k], -static_cast<float>(maxShiftReg), static_cast<float>(maxShiftReg));
                        const float ndy = clampf(curDY + dys[k], -static_cast<float>(maxShiftReg), static_cast<float>(maxShiftReg));
                        const float sc = evalRingZNCC(regOrig.data(), regAI.data(), regRing.data(), rw, rh, ndx, ndy, curSX, curSY, 1);
                        if (sc > bestScore + 1e-4f) {
                            bestScore = sc;
                            curDX = ndx;
                            curDY = ndy;
                            improved = true;
                        }
                    }

                    // Refine isotropic + anisotropic scale (sx, sy)
                    const float dsx[6] = { stepScale, -stepScale, stepScale, -stepScale, 0.0f, 0.0f };
                    const float dsy[6] = { stepScale, -stepScale, 0.0f, 0.0f, stepScale, -stepScale };
                    for (int32_t k = 0; k < 6; ++k) {
                        const float nsx = clampf(curSX + dsx[k], 1.0f - maxScaleDev, 1.0f + maxScaleDev);
                        const float nsy = clampf(curSY + dsy[k], 1.0f - maxScaleDev, 1.0f + maxScaleDev);
                        const float sc = evalRingZNCC(regOrig.data(), regAI.data(), regRing.data(), rw, rh, curDX, curDY, nsx, nsy, 1);
                        if (sc > bestScore + 1e-4f) {
                            bestScore = sc;
                            curSX = nsx;
                            curSY = nsy;
                            improved = true;
                        }
                    }
                }
                stepXY *= 0.45f;
                stepScale *= 0.45f;
            }
        }

        finalRingNCC = bestScore;
        bestDX = curDX * (static_cast<float>(cropWidth) / static_cast<float>(rw));
        bestDY = curDY * (static_cast<float>(cropHeight) / static_cast<float>(rh));
        bestSX = curSX;
        bestSY = curSY;
    }

    // Layer 3: Hallucination / Context Consistency Gate
    if (regRingPixels >= 64 && finalRingNCC < minRingNCC) {
        // Refuse to corrupt original photo — copy original untouched
        for (int32_t y = 0; y < cropHeight; ++y) {
            std::memcpy(
                dstCropBGRA + static_cast<std::size_t>(y) * static_cast<std::size_t>(dstStride),
                safeOrig + static_cast<std::size_t>(y) * static_cast<std::size_t>(safeOrigStride),
                static_cast<std::size_t>(cropWidth) * 4u
            );
        }
        if (outDiag) {
            const auto t1 = std::chrono::steady_clock::now();
            outDiag->ringNCC = finalRingNCC;
            outDiag->shiftX = bestDX;
            outDiag->shiftY = bestDY;
            outDiag->scaleX = bestSX;
            outDiag->scaleY = bestSY;
            outDiag->boundaryColorDeltaY = 0.0f;
            outDiag->passedGate = 0;
            outDiag->elapsedMs = static_cast<float>(std::chrono::duration<double, std::milli>(t1 - t0).count());
        }
        return 1;
    }

    // Single-pass Catmull-Rom resample + geometric inverse warp from AI image -> (cropWidth, cropHeight)
    std::vector<float> origR(totalPx), origG(totalPx), origB(totalPx);
    std::vector<float> aiR(totalPx), aiG(totalPx), aiB(totalPx);

    const float cropCX = static_cast<float>(cropWidth) * 0.5f;
    const float cropCY = static_cast<float>(cropHeight) * 0.5f;
    const float cropToAIX = static_cast<float>(aiWidth) / static_cast<float>(cropWidth);
    const float cropToAIY = static_cast<float>(aiHeight) / static_cast<float>(cropHeight);
    constexpr float inv255 = 1.0f / 255.0f;

    for (int32_t y = 0; y < cropHeight; ++y) {
        const uint8_t* oRow = safeOrig + static_cast<std::size_t>(y) * static_cast<std::size_t>(safeOrigStride);
        const float alignedY = (static_cast<float>(y) - cropCY) * bestSY + cropCY + bestDY;
        const float fy = (alignedY + 0.5f) * cropToAIY - 0.5f;
        const std::size_t rowOff = static_cast<std::size_t>(y) * static_cast<std::size_t>(cropWidth);

        for (int32_t x = 0; x < cropWidth; ++x) {
            const int32_t p = x * 4;
            const std::size_t idx = rowOff + static_cast<std::size_t>(x);
            origB[idx] = static_cast<float>(oRow[p + 0]) * inv255;
            origG[idx] = static_cast<float>(oRow[p + 1]) * inv255;
            origR[idx] = static_cast<float>(oRow[p + 2]) * inv255;

            const float alignedX = (static_cast<float>(x) - cropCX) * bestSX + cropCX + bestDX;
            const float fx = (alignedX + 0.5f) * cropToAIX - 0.5f;
            sampleBGRACatmullRom(aiResultBGRA, aiWidth, aiHeight, aiStride, fx, fy, aiR[idx], aiG[idx], aiB[idx]);
        }
    }

    // Layer 4: Boundary Luminance/Chroma Matching + Authentic Sensor Micro-Grain Synthesis
    float colorDeltaYReport = 0.0f;
    const int32_t beltOuterR = std::max(10, featherR + 10);
    std::vector<uint8_t> beltOuter(totalPx, 0);
    dilateBinaryMask(binMask.data(), beltOuter.data(), cropWidth, cropHeight, beltOuterR);

    if (cfg.enableColorMatch != 0 || cfg.enableGrainMatch != 0) {
        double oSumY = 0.0, aSumY = 0.0, oSumY2 = 0.0, aSumY2 = 0.0;
        double oSumCb = 0.0, aSumCb = 0.0, oSumCr = 0.0, aSumCr = 0.0;
        double oNoiseAcc = 0.0, aNoiseAcc = 0.0;
        int64_t beltCount = 0;

        for (int32_t y = 1; y < cropHeight - 1; ++y) {
            const std::size_t rowOff = static_cast<std::size_t>(y) * static_cast<std::size_t>(cropWidth);
            for (int32_t x = 1; x < cropWidth - 1; ++x) {
                const std::size_t idx = rowOff + static_cast<std::size_t>(x);
                if (beltOuter[idx] == 0 || guardMask[idx] != 0) continue;

                const float oy = 0.2126f * origR[idx] + 0.7152f * origG[idx] + 0.0722f * origB[idx];
                const float ay = 0.2126f * aiR[idx] + 0.7152f * aiG[idx] + 0.0722f * aiB[idx];
                const float ocb = origB[idx] - oy;
                const float ocr = origR[idx] - oy;
                const float acb = aiB[idx] - ay;
                const float acr = aiR[idx] - ay;

                oSumY += static_cast<double>(oy);
                aSumY += static_cast<double>(ay);
                oSumY2 += static_cast<double>(oy * oy);
                aSumY2 += static_cast<double>(ay * ay);
                oSumCb += static_cast<double>(ocb);
                aSumCb += static_cast<double>(acb);
                oSumCr += static_cast<double>(ocr);
                aSumCr += static_cast<double>(acr);

                // High-pass residual estimator for authentic sensor micro-grain level
                const float oAvg = 0.25f * (
                    origG[idx - 1] + origG[idx + 1] +
                    origG[idx - static_cast<std::size_t>(cropWidth)] + origG[idx + static_cast<std::size_t>(cropWidth)]
                );
                const float aAvg = 0.25f * (
                    aiG[idx - 1] + aiG[idx + 1] +
                    aiG[idx - static_cast<std::size_t>(cropWidth)] + aiG[idx + static_cast<std::size_t>(cropWidth)]
                );
                oNoiseAcc += static_cast<double>(std::fabs(origG[idx] - oAvg));
                aNoiseAcc += static_cast<double>(std::fabs(aiG[idx] - aAvg));
                ++beltCount;
            }
        }

        if (beltCount >= 64) {
            const double invB = 1.0 / static_cast<double>(beltCount);
            const float meanOY = static_cast<float>(oSumY * invB);
            const float meanAY = static_cast<float>(aSumY * invB);
            const float stdOY = std::sqrt(std::max(0.0f, static_cast<float>(oSumY2 * invB) - meanOY * meanOY));
            const float stdAY = std::sqrt(std::max(0.0f, static_cast<float>(aSumY2 * invB) - meanAY * meanAY));

            const float gainY = (cfg.enableColorMatch != 0)
                ? clampf(stdOY / std::max(stdAY, 0.025f), cfg.isEraseMode ? 0.75f : 0.84f, cfg.isEraseMode ? 1.32f : 1.20f)
                : 1.0f;
            const float biasY = (cfg.enableColorMatch != 0)
                ? clampf(meanOY - meanAY * gainY, -0.16f, 0.16f)
                : 0.0f;
            const float biasCb = (cfg.enableColorMatch != 0)
                ? clampf(static_cast<float>((oSumCb - aSumCb) * invB), -0.07f, 0.07f)
                : 0.0f;
            const float biasCr = (cfg.enableColorMatch != 0)
                ? clampf(static_cast<float>((oSumCr - aSumCr) * invB), -0.07f, 0.07f)
                : 0.0f;
            colorDeltaYReport = biasY;

            const float oGrain = static_cast<float>(oNoiseAcc * invB);
            const float aGrain = static_cast<float>(aNoiseAcc * invB);
            const float grainStrength = (cfg.enableGrainMatch != 0 && oGrain > aGrain * 1.12f)
                ? clampf((oGrain - aGrain) * 0.95f, 0.0f, 0.024f)
                : 0.0f;

            for (int32_t y = 0; y < cropHeight; ++y) {
                const std::size_t rowOff = static_cast<std::size_t>(y) * static_cast<std::size_t>(cropWidth);
                for (int32_t x = 0; x < cropWidth; ++x) {
                    const std::size_t idx = rowOff + static_cast<std::size_t>(x);
                    const float ay = 0.2126f * aiR[idx] + 0.7152f * aiG[idx] + 0.0722f * aiB[idx];
                    const float grain = (grainStrength > 0.0005f) ? (fastGrainNoise(x, y) * grainStrength) : 0.0f;
                    const float newY = clampf(ay * gainY + biasY + grain, 0.0f, 1.0f);
                    const float cb = (aiB[idx] - ay) + biasCb;
                    const float cr = (aiR[idx] - ay) + biasCr;
                    // BT.709 Y/Cb/Cr inverse (G = Y - 0.2126/0.7152*cr - 0.0722/0.7152*cb)
                    aiR[idx] = clampf(newY + cr, 0.0f, 1.0f);
                    aiB[idx] = clampf(newY + cb, 0.0f, 1.0f);
                    aiG[idx] = clampf(newY - 0.29726f * cr - 0.10095f * cb, 0.0f, 1.0f);
                }
            }
        }
    }

    // Layer 5: Feathered Mask + 4-Level Multi-Band Laplacian Pyramid Blending + Strict Outside-Mask Lock
    std::vector<float> maskRaw(totalPx);
    std::vector<float> maskTmp(totalPx);
    std::vector<float> maskSoft(totalPx);
    for (int32_t y = 0; y < cropHeight; ++y) {
        const uint8_t* mRow = maskAlpha + static_cast<std::size_t>(y) * static_cast<std::size_t>(maskStride);
        float* fRow = maskRaw.data() + static_cast<std::size_t>(y) * static_cast<std::size_t>(cropWidth);
        for (int32_t x = 0; x < cropWidth; ++x) {
            fRow[x] = static_cast<float>(mRow[x]) * inv255;
        }
    }

    // 2-pass box blur produces smooth C^1 feathered transition while strictly keeping core brush = 1.0
    const int32_t halfFeather = std::max(2, featherR / 2);
    boxBlurFloat(maskRaw.data(), maskTmp.data(), maskSoft.data(), cropWidth, cropHeight, halfFeather);
    boxBlurFloat(maskSoft.data(), maskTmp.data(), maskRaw.data(), cropWidth, cropHeight, halfFeather);

    // Build strict outer containment support (bit-exact original outside feathered support!)
    std::vector<uint8_t> strictSupport(totalPx, 0);
    dilateBinaryMask(binMask.data(), strictSupport.data(), cropWidth, cropHeight, featherR);

    for (std::size_t i = 0; i < totalPx; ++i) {
        if (strictSupport[i] == 0) {
            maskSoft[i] = 0.0f;
        } else {
            // Keep interior core solid 1.0, smoothly feather rim
            const float core = (binMask[i] != 0) ? 1.0f : 0.0f;
            maskSoft[i] = clampf(std::max(maskRaw[i], core * 0.92f + maskRaw[i] * 0.08f), 0.0f, 1.0f);
        }
    }

    std::vector<float> outR(totalPx), outG(totalPx), outB(totalPx);
    laplacianPyramidBlendChannel(origR.data(), aiR.data(), maskSoft.data(), outR.data(), cropWidth, cropHeight);
    laplacianPyramidBlendChannel(origG.data(), aiG.data(), maskSoft.data(), outG.data(), cropWidth, cropHeight);
    laplacianPyramidBlendChannel(origB.data(), aiB.data(), maskSoft.data(), outB.data(), cropWidth, cropHeight);

    // Final writeback: strictly bit-exact original pixels wherever strictSupport == 0!
    for (int32_t y = 0; y < cropHeight; ++y) {
        const uint8_t* oRow = safeOrig + static_cast<std::size_t>(y) * static_cast<std::size_t>(safeOrigStride);
        uint8_t* dRow = dstCropBGRA + static_cast<std::size_t>(y) * static_cast<std::size_t>(dstStride);
        const std::size_t rowOff = static_cast<std::size_t>(y) * static_cast<std::size_t>(cropWidth);

        for (int32_t x = 0; x < cropWidth; ++x) {
            const std::size_t idx = rowOff + static_cast<std::size_t>(x);
            const int32_t p = x * 4;
            if (strictSupport[idx] == 0) {
                dRow[p + 0] = oRow[p + 0];
                dRow[p + 1] = oRow[p + 1];
                dRow[p + 2] = oRow[p + 2];
                dRow[p + 3] = oRow[p + 3];
            } else {
                // Preserve full 4-level Laplacian multi-band seamless blend across interior & transition,
                // tapering cleanly to bit-exact original only at the outermost fringe of strictSupport.
                const float w = clampf(maskSoft[idx] * 2.5f, 0.0f, 1.0f);
                const float bMix = origB[idx] + (outB[idx] - origB[idx]) * w;
                const float gMix = origG[idx] + (outG[idx] - origG[idx]) * w;
                const float rMix = origR[idx] + (outR[idx] - origR[idx]) * w;
                dRow[p + 0] = floatToByte(bMix);
                dRow[p + 1] = floatToByte(gMix);
                dRow[p + 2] = floatToByte(rMix);
                dRow[p + 3] = oRow[p + 3];
            }
        }
    }

    if (outDiag) {
        const auto t1 = std::chrono::steady_clock::now();
        outDiag->ringNCC = finalRingNCC;
        outDiag->shiftX = bestDX;
        outDiag->shiftY = bestDY;
        outDiag->scaleX = bestSX;
        outDiag->scaleY = bestSY;
        outDiag->boundaryColorDeltaY = colorDeltaYReport;
        outDiag->passedGate = 1;
        outDiag->elapsedMs = static_cast<float>(std::chrono::duration<double, std::milli>(t1 - t0).count());
    }

    return 1;
}

int32_t naec_prefill_erase_hole_bgra(
    const uint8_t* origCropBGRA,
    int32_t cropWidth,
    int32_t cropHeight,
    int32_t origStride,
    const uint8_t* maskAlpha,
    int32_t maskStride,
    int32_t dilatePx,
    uint8_t* dstCropBGRA,
    int32_t dstStride
) {
    if (!origCropBGRA || !maskAlpha || !dstCropBGRA ||
        cropWidth < kMinDim || cropHeight < kMinDim ||
        origStride < cropWidth * 4 || maskStride < cropWidth ||
        dstStride < cropWidth * 4) {
        return 0;
    }
    const int64_t totalPx64 = static_cast<int64_t>(cropWidth) * static_cast<int64_t>(cropHeight);
    if (totalPx64 <= 0 || totalPx64 > kMaxCropPixels) {
        return 0;
    }
    const std::size_t totalPx = static_cast<std::size_t>(totalPx64);

    // Handle aliasing cleanly if dstCropBGRA == origCropBGRA
    std::vector<uint8_t> origCopy;
    const uint8_t* safeOrig = origCropBGRA;
    int32_t safeOrigStride = origStride;
    if (dstCropBGRA == origCropBGRA) {
        const std::size_t rowBytes = static_cast<std::size_t>(cropWidth) * 4u;
        origCopy.resize(rowBytes * static_cast<std::size_t>(cropHeight));
        for (int32_t y = 0; y < cropHeight; ++y) {
            std::memcpy(
                origCopy.data() + static_cast<std::size_t>(y) * rowBytes,
                origCropBGRA + static_cast<std::size_t>(y) * static_cast<std::size_t>(origStride),
                rowBytes
            );
        }
        safeOrig = origCopy.data();
        safeOrigStride = cropWidth * 4;
    }

    // Build binary brush mask + slight dilation to remove dark object rim slivers
    std::vector<uint8_t> binMask(totalPx, 0);
    int64_t rawMaskCount = 0;
    for (int32_t y = 0; y < cropHeight; ++y) {
        const uint8_t* mRow = maskAlpha + static_cast<std::size_t>(y) * static_cast<std::size_t>(maskStride);
        uint8_t* bRow = binMask.data() + static_cast<std::size_t>(y) * static_cast<std::size_t>(cropWidth);
        for (int32_t x = 0; x < cropWidth; ++x) {
            if (mRow[x] > 16u) {
                bRow[x] = 1;
                ++rawMaskCount;
            }
        }
    }
    if (rawMaskCount < 4) {
        for (int32_t y = 0; y < cropHeight; ++y) {
            std::memcpy(
                dstCropBGRA + static_cast<std::size_t>(y) * static_cast<std::size_t>(dstStride),
                safeOrig + static_cast<std::size_t>(y) * static_cast<std::size_t>(safeOrigStride),
                static_cast<std::size_t>(cropWidth) * 4u
            );
        }
        return 1;
    }

    const int32_t minSide = std::min(cropWidth, cropHeight);
    const int32_t pad = (dilatePx > 0) ? clampi(dilatePx, 1, 16) : clampi(minSide / 96, 2, 6);
    std::vector<uint8_t> hole0(totalPx, 0);
    dilateBinaryMask(binMask.data(), hole0.data(), cropWidth, cropHeight, pad);

    // Build multi-scale pyramid of RGB + hole mask down to <= 32px
    struct Level {
        int32_t w = 0;
        int32_t h = 0;
        std::vector<float> r;
        std::vector<float> g;
        std::vector<float> b;
        std::vector<uint8_t> hole; // 1 = unknown (solve), 0 = known boundary
    };
    std::vector<Level> pyr;
    pyr.reserve(8);

    Level base;
    base.w = cropWidth;
    base.h = cropHeight;
    base.r.resize(totalPx);
    base.g.resize(totalPx);
    base.b.resize(totalPx);
    base.hole = std::move(hole0);
    constexpr float inv255 = 1.0f / 255.0f;

    // Also compute mean color of the outer border ring as safe fallback if the entire coarsest level is masked
    double bSumR = 0.0, bSumG = 0.0, bSumB = 0.0;
    int64_t bCount = 0;
    for (int32_t y = 0; y < cropHeight; ++y) {
        const uint8_t* oRow = safeOrig + static_cast<std::size_t>(y) * static_cast<std::size_t>(safeOrigStride);
        const std::size_t rowOff = static_cast<std::size_t>(y) * static_cast<std::size_t>(cropWidth);
        for (int32_t x = 0; x < cropWidth; ++x) {
            const std::size_t idx = rowOff + static_cast<std::size_t>(x);
            const int32_t p = x * 4;
            const float bf = static_cast<float>(oRow[p + 0]) * inv255;
            const float gf = static_cast<float>(oRow[p + 1]) * inv255;
            const float rf = static_cast<float>(oRow[p + 2]) * inv255;
            base.b[idx] = bf;
            base.g[idx] = gf;
            base.r[idx] = rf;
            if (base.hole[idx] == 0) {
                bSumR += static_cast<double>(rf);
                bSumG += static_cast<double>(gf);
                bSumB += static_cast<double>(bf);
                ++bCount;
            }
        }
    }
    const float fallbackR = (bCount > 0) ? static_cast<float>(bSumR / static_cast<double>(bCount)) : 0.5f;
    const float fallbackG = (bCount > 0) ? static_cast<float>(bSumG / static_cast<double>(bCount)) : 0.5f;
    const float fallbackB = (bCount > 0) ? static_cast<float>(bSumB / static_cast<double>(bCount)) : 0.5f;

    pyr.push_back(std::move(base));

    while (pyr.back().w > 32 || pyr.back().h > 32) {
        const Level& prev = pyr.back();
        const int32_t nw = std::max(8, (prev.w + 1) / 2);
        const int32_t nh = std::max(8, (prev.h + 1) / 2);
        if (nw == prev.w && nh == prev.h) break;

        Level next;
        next.w = nw;
        next.h = nh;
        const std::size_t nn = static_cast<std::size_t>(nw) * static_cast<std::size_t>(nh);
        next.r.assign(nn, fallbackR);
        next.g.assign(nn, fallbackG);
        next.b.assign(nn, fallbackB);
        next.hole.assign(nn, 1);

        for (int32_t y = 0; y < nh; ++y) {
            const int32_t sy0 = std::min(y * 2, prev.h - 1);
            const int32_t sy1 = std::min(y * 2 + 1, prev.h - 1);
            for (int32_t x = 0; x < nw; ++x) {
                const int32_t sx0 = std::min(x * 2, prev.w - 1);
                const int32_t sx1 = std::min(x * 2 + 1, prev.w - 1);
                const int32_t xs[2] = { sx0, sx1 };
                const int32_t ys[2] = { sy0, sy1 };
                float sr = 0.0f, sg = 0.0f, sb = 0.0f;
                int32_t validCnt = 0;
                for (int32_t jy = 0; jy < 2; ++jy) {
                    const std::size_t rOff = static_cast<std::size_t>(ys[jy]) * static_cast<std::size_t>(prev.w);
                    for (int32_t ix = 0; ix < 2; ++ix) {
                        const std::size_t pIdx = rOff + static_cast<std::size_t>(xs[ix]);
                        if (prev.hole[pIdx] == 0) {
                            sr += prev.r[pIdx];
                            sg += prev.g[pIdx];
                            sb += prev.b[pIdx];
                            ++validCnt;
                        }
                    }
                }
                const std::size_t nIdx = static_cast<std::size_t>(y) * static_cast<std::size_t>(nw) + static_cast<std::size_t>(x);
                if (validCnt > 0) {
                    const float invV = 1.0f / static_cast<float>(validCnt);
                    next.r[nIdx] = sr * invV;
                    next.g[nIdx] = sg * invV;
                    next.b[nIdx] = sb * invV;
                    next.hole[nIdx] = 0;
                }
            }
        }
        pyr.push_back(std::move(next));
    }

    auto relaxHarmonic = [](Level& lv, int32_t iters, float omega) {
        const int32_t w = lv.w;
        const int32_t h = lv.h;
        for (int32_t it = 0; it < iters; ++it) {
            for (int32_t y = 0; y < h; ++y) {
                const int32_t ym = std::max(0, y - 1);
                const int32_t yp = std::min(h - 1, y + 1);
                const std::size_t r0 = static_cast<std::size_t>(y) * static_cast<std::size_t>(w);
                const std::size_t rm = static_cast<std::size_t>(ym) * static_cast<std::size_t>(w);
                const std::size_t rp = static_cast<std::size_t>(yp) * static_cast<std::size_t>(w);
                for (int32_t x = 0; x < w; ++x) {
                    const std::size_t idx = r0 + static_cast<std::size_t>(x);
                    if (lv.hole[idx] == 0) continue;
                    const int32_t xm = std::max(0, x - 1);
                    const int32_t xp = std::min(w - 1, x + 1);
                    const std::size_t iL = r0 + static_cast<std::size_t>(xm);
                    const std::size_t iR = r0 + static_cast<std::size_t>(xp);
                    const std::size_t iU = rm + static_cast<std::size_t>(x);
                    const std::size_t iD = rp + static_cast<std::size_t>(x);

                    const float avgR = 0.25f * (lv.r[iL] + lv.r[iR] + lv.r[iU] + lv.r[iD]);
                    const float avgG = 0.25f * (lv.g[iL] + lv.g[iR] + lv.g[iU] + lv.g[iD]);
                    const float avgB = 0.25f * (lv.b[iL] + lv.b[iR] + lv.b[iU] + lv.b[iD]);
                    lv.r[idx] = clampf(lv.r[idx] + omega * (avgR - lv.r[idx]), 0.0f, 1.0f);
                    lv.g[idx] = clampf(lv.g[idx] + omega * (avgG - lv.g[idx]), 0.0f, 1.0f);
                    lv.b[idx] = clampf(lv.b[idx] + omega * (avgB - lv.b[idx]), 0.0f, 1.0f);
                }
            }
        }
    };

    // Solve coarsest level first
    {
        Level& top = pyr.back();
        for (std::size_t i = 0; i < top.hole.size(); ++i) {
            if (top.hole[i] != 0) {
                top.r[i] = fallbackR;
                top.g[i] = fallbackG;
                top.b[i] = fallbackB;
            }
        }
        relaxHarmonic(top, 48, 1.55f);
    }

    // Coarse-to-fine prolongation + harmonic smoothing strictly inside hole
    for (int32_t li = static_cast<int32_t>(pyr.size()) - 2; li >= 0; --li) {
        const Level& coarse = pyr[static_cast<std::size_t>(li + 1)];
        Level& fine = pyr[static_cast<std::size_t>(li)];
        const float sx = static_cast<float>(coarse.w) / static_cast<float>(std::max(1, fine.w));
        const float sy = static_cast<float>(coarse.h) / static_cast<float>(std::max(1, fine.h));
        for (int32_t y = 0; y < fine.h; ++y) {
            const float fy = (static_cast<float>(y) + 0.5f) * sy - 0.5f;
            const std::size_t rOff = static_cast<std::size_t>(y) * static_cast<std::size_t>(fine.w);
            for (int32_t x = 0; x < fine.w; ++x) {
                const std::size_t idx = rOff + static_cast<std::size_t>(x);
                if (fine.hole[idx] == 0) continue;
                const float fx = (static_cast<float>(x) + 0.5f) * sx - 0.5f;
                fine.r[idx] = sampleFloatBilinear(coarse.r.data(), coarse.w, coarse.h, fx, fy);
                fine.g[idx] = sampleFloatBilinear(coarse.g.data(), coarse.w, coarse.h, fx, fy);
                fine.b[idx] = sampleFloatBilinear(coarse.b.data(), coarse.w, coarse.h, fx, fy);
            }
        }
        const int32_t iters = (li == 0) ? 14 : 20;
        relaxHarmonic(fine, iters, 1.45f);
    }

    const Level& solved = pyr[0];
    for (int32_t y = 0; y < cropHeight; ++y) {
        const uint8_t* oRow = safeOrig + static_cast<std::size_t>(y) * static_cast<std::size_t>(safeOrigStride);
        uint8_t* dRow = dstCropBGRA + static_cast<std::size_t>(y) * static_cast<std::size_t>(dstStride);
        const std::size_t rowOff = static_cast<std::size_t>(y) * static_cast<std::size_t>(cropWidth);
        for (int32_t x = 0; x < cropWidth; ++x) {
            const std::size_t idx = rowOff + static_cast<std::size_t>(x);
            const int32_t p = x * 4;
            if (solved.hole[idx] == 0) {
                dRow[p + 0] = oRow[p + 0];
                dRow[p + 1] = oRow[p + 1];
                dRow[p + 2] = oRow[p + 2];
                dRow[p + 3] = oRow[p + 3];
            } else {
                dRow[p + 0] = floatToByte(solved.b[idx]);
                dRow[p + 1] = floatToByte(solved.g[idx]);
                dRow[p + 2] = floatToByte(solved.r[idx]);
                dRow[p + 3] = oRow[p + 3];
            }
        }
    }
    return 1;
}

int32_t naec_measure_inside_mask_change_bgra(
    const uint8_t* origCropBGRA,
    const uint8_t* editedCropBGRA,
    int32_t cropWidth,
    int32_t cropHeight,
    int32_t origStride,
    int32_t editedStride,
    const uint8_t* maskAlpha,
    int32_t maskStride,
    NAECInsideMaskMetrics* outMetrics
) {
    if (!origCropBGRA || !editedCropBGRA || !maskAlpha || !outMetrics ||
        cropWidth < kMinDim || cropHeight < kMinDim ||
        origStride < cropWidth * 4 || editedStride < cropWidth * 4 ||
        maskStride < cropWidth) {
        return 0;
    }

    double sumO = 0.0, sumE = 0.0;
    double sumOO = 0.0, sumEE = 0.0, sumOE = 0.0;
    double sumDiff = 0.0;
    int64_t count = 0;
    int64_t diffHist[256] = {};

    for (int32_t y = 0; y < cropHeight; ++y) {
        const uint8_t* oRow = origCropBGRA + static_cast<std::size_t>(y) * static_cast<std::size_t>(origStride);
        const uint8_t* eRow = editedCropBGRA + static_cast<std::size_t>(y) * static_cast<std::size_t>(editedStride);
        const uint8_t* mRow = maskAlpha + static_cast<std::size_t>(y) * static_cast<std::size_t>(maskStride);
        for (int32_t x = 0; x < cropWidth; ++x) {
            if (mRow[x] <= 32u) continue;
            const int32_t p = x * 4;
            const double oy = static_cast<double>(bgraToLuma01(oRow[p + 0], oRow[p + 1], oRow[p + 2]));
            const double ey = static_cast<double>(bgraToLuma01(eRow[p + 0], eRow[p + 1], eRow[p + 2]));
            sumO += oy;
            sumE += ey;
            sumOO += oy * oy;
            sumEE += ey * ey;
            sumOE += oy * ey;

            const int32_t db = std::abs(static_cast<int32_t>(oRow[p + 0]) - static_cast<int32_t>(eRow[p + 0]));
            const int32_t dg = std::abs(static_cast<int32_t>(oRow[p + 1]) - static_cast<int32_t>(eRow[p + 1]));
            const int32_t dr = std::abs(static_cast<int32_t>(oRow[p + 2]) - static_cast<int32_t>(eRow[p + 2]));
            const int32_t maxD = std::max(dr, std::max(dg, db));
            diffHist[clampi(maxD, 0, 255)] += 1;
            sumDiff += static_cast<double>(maxD) / 255.0;
            ++count;
        }
    }

    if (count < 16) {
        outMetrics->insideNCC = 0.0f;
        outMetrics->insideMAD = 0.0f;
        outMetrics->insideP90Diff = 0.0f;
        outMetrics->origInsideStd = 0.0f;
        outMetrics->didNotErase = 0;
        return 1;
    }

    const double invN = 1.0 / static_cast<double>(count);
    const double meanO = sumO * invN;
    const double meanE = sumE * invN;
    const double varO = std::max(0.0, sumOO * invN - meanO * meanO);
    const double varE = std::max(0.0, sumEE * invN - meanE * meanE);
    const float origStd = static_cast<float>(std::sqrt(varO));
    const double denom = std::sqrt(varO * varE);
    const float ncc = (denom > 1e-6)
        ? clampf(static_cast<float>((sumOE * invN - meanO * meanE) / denom), -1.0f, 1.0f)
        : 0.0f;
    const float mad = static_cast<float>(sumDiff * invN);

    const int64_t targetP90 = static_cast<int64_t>(static_cast<double>(count) * 0.90);
    int64_t acc = 0;
    int32_t p90Bin = 0;
    for (int32_t b = 0; b < 256; ++b) {
        acc += diffHist[b];
        if (acc >= targetP90) {
            p90Bin = b;
            break;
        }
    }
    const float p90Diff = static_cast<float>(p90Bin) / 255.0f;

    // Detect AI no-op: masked region had distinct object structure (`origStd > 0.022`) AND
    // either the 90th-percentile pixel barely moved (< 0.095) OR structure remained almost identical
    // (`ncc > 0.80` with tiny `mad < 0.055`, matching VAE re-encoding of the un-erased object!).
    const bool noOp = (origStd > 0.022f) &&
                      (p90Diff < 0.095f || (ncc > 0.80f && mad < 0.055f));

    outMetrics->insideNCC = ncc;
    outMetrics->insideMAD = mad;
    outMetrics->insideP90Diff = p90Diff;
    outMetrics->origInsideStd = origStd;
    outMetrics->didNotErase = noOp ? 1 : 0;
    return 1;
}

} // extern "C"
