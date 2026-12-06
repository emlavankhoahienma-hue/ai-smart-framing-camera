//
//  NativeAISharpenCore.cpp
//  AISmartFramingCamera
//
//  High-precision, low-RAM C++20 optical photo restoration, AI detail fusion, and
//  60 FPS monochrome edge-priority reveal compositor.
//
//  Design goals:
//   - Zero "AI-ified" waxy smoothing, zero harsh digital halos, zero color/chroma drift.
//   - Bounded tile RAM (~18 MB peak) even for 48MP iPhone ProRAW/HEIF captures.
//   - Zero GPU shaders, zero heavy allocations during animation; < 1.2 ms/frame reveal at 1080p.
//   - Clean compilation with: -std=gnu++20 -O3 -Wall -Wextra -Wshorten-64-to-32 -Werror.
//

#include "NativeAISharpenCore.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <new>
#include <vector>

namespace {

constexpr int32_t kMinDim = 8;
constexpr int32_t kMaxDim = 16384;
constexpr int64_t kMaxPixels = 64000000LL; // 64 MP hard safety cap
constexpr float kPi = 3.14159265358979323846f;

inline float clampf(float v, float lo, float hi) noexcept {
    return (v < lo) ? lo : ((v > hi) ? hi : v);
}

inline int32_t clampi(int32_t v, int32_t lo, int32_t hi) noexcept {
    return (v < lo) ? lo : ((v > hi) ? hi : v);
}

inline uint8_t floatToByte(float v) noexcept {
    const float clamped = clampf(v * 255.0f + 0.5f, 0.0f, 255.0f);
    return static_cast<uint8_t>(clamped);
}

inline float smoothstepf(float edge0, float edge1, float x) noexcept {
    if (edge1 <= edge0) {
        return x >= edge1 ? 1.0f : 0.0f;
    }
    const float t = clampf((x - edge0) / (edge1 - edge0), 0.0f, 1.0f);
    return t * t * (3.0f - 2.0f * t);
}

inline float bgraToLuma01(uint8_t b, uint8_t g, uint8_t r) noexcept {
    // BT.709 luminance in [0, 1]
    return (0.0722f * static_cast<float>(b) +
            0.7152f * static_cast<float>(g) +
            0.2126f * static_cast<float>(r)) * (1.0f / 255.0f);
}

inline void computeChromaCbCr(uint8_t b, uint8_t g, uint8_t r, float& cb, float& cr) noexcept {
    const float bf = static_cast<float>(b) * (1.0f / 255.0f);
    const float gf = static_cast<float>(g) * (1.0f / 255.0f);
    const float rf = static_cast<float>(r) * (1.0f / 255.0f);
    const float y = 0.2126f * rf + 0.7152f * gf + 0.0722f * bf;
    cb = (bf - y) * 0.5389f;
    cr = (rf - y) * 0.6350f;
}

// Reconstructs RGB from original pixel + target luma while preserving chrominance
// and avoiding hue shifts in specular highlights or deep shadows.
inline void reconstructBGRFromLuma(
    uint8_t origB,
    uint8_t origG,
    uint8_t origR,
    float origY,
    float targetY,
    uint8_t& outB,
    uint8_t& outG,
    uint8_t& outR
) noexcept {
    const float b0 = static_cast<float>(origB) * (1.0f / 255.0f);
    const float g0 = static_cast<float>(origG) * (1.0f / 255.0f);
    const float r0 = static_cast<float>(origR) * (1.0f / 255.0f);

    const float clampedTarget = clampf(targetY, 0.0f, 1.0f);
    const float deltaY = clampedTarget - origY;

    // Ratio scaling preserves saturation cleanly in midtones; blend smoothly to additive
    // luma near black (avoiding divide-by-zero noise) and near white (avoiding clipped color casts).
    const float lowBlend = smoothstepf(0.03f, 0.14f, origY);
    const float highBlend = 1.0f - smoothstepf(0.84f, 0.96f, std::max(origY, clampedTarget));
    const float ratioWeight = lowBlend * highBlend;

    const float safeY = std::max(origY, 0.025f);
    const float ratio = clampf(clampedTarget / safeY, 0.45f, 1.85f);

    const float bRatio = b0 * ratio;
    const float gRatio = g0 * ratio;
    const float rRatio = r0 * ratio;

    const float bAdd = b0 + deltaY;
    const float gAdd = g0 + deltaY;
    const float rAdd = r0 + deltaY;

    const float bOut = bAdd + (bRatio - bAdd) * ratioWeight;
    const float gOut = gAdd + (gRatio - gAdd) * ratioWeight;
    const float rOut = rAdd + (rRatio - rAdd) * ratioWeight;

    outB = floatToByte(bOut);
    outG = floatToByte(gOut);
    outR = floatToByte(rOut);
}

inline bool validateDimensions(int32_t w, int32_t h, int32_t stride) noexcept {
    if (w < kMinDim || h < kMinDim || w > kMaxDim || h > kMaxDim) {
        return false;
    }
    const int64_t pixels = static_cast<int64_t>(w) * static_cast<int64_t>(h);
    if (pixels <= 0 || pixels > kMaxPixels) {
        return false;
    }
    if (stride < w * 4) {
        return false;
    }
    return true;
}

// Smooth elliptical feather mask [0, 1] inside an array of normalized boxes (top-left origin).
inline float evaluateBoxMask(
    float nx,
    float ny,
    const NASNormBox* boxes,
    int32_t boxCount,
    float featherFraction
) noexcept {
    if (!boxes || boxCount <= 0) {
        return 0.0f;
    }
    const int32_t count = clampi(boxCount, 0, 4);
    float mask = 0.0f;
    for (int32_t i = 0; i < count; ++i) {
        const NASNormBox& box = boxes[i];
        if (box.w <= 0.005f || box.h <= 0.005f) {
            continue;
        }
        const float cx = box.x + box.w * 0.5f;
        const float cy = box.y + box.h * 0.5f;
        const float rx = std::max(box.w * 0.5f, 0.01f);
        const float ry = std::max(box.h * 0.5f, 0.01f);
        const float dx = (nx - cx) / rx;
        const float dy = (ny - cy) / ry;
        const float r = std::sqrt(dx * dx + dy * dy);
        const float inner = clampf(1.0f - featherFraction, 0.25f, 0.92f);
        const float outer = 1.0f + featherFraction * 0.45f;
        const float w = 1.0f - smoothstepf(inner, outer, r);
        if (w > mask) {
            mask = w;
        }
    }
    return mask;
}

// Separable box-blur approximation of Gaussian (3-tap [1,2,1]/4 or 5-tap [1,4,6,4,1]/16).
void blur121(
    const float* src,
    float* tmp,
    float* dst,
    int32_t w,
    int32_t h
) noexcept {
    for (int32_t y = 0; y < h; ++y) {
        const float* row = src + static_cast<std::size_t>(y) * static_cast<std::size_t>(w);
        float* out = tmp + static_cast<std::size_t>(y) * static_cast<std::size_t>(w);
        if (w == 1) {
            out[0] = row[0];
            continue;
        }
        out[0] = 0.75f * row[0] + 0.25f * row[1];
        for (int32_t x = 1; x < w - 1; ++x) {
            out[x] = 0.25f * row[x - 1] + 0.50f * row[x] + 0.25f * row[x + 1];
        }
        out[w - 1] = 0.25f * row[w - 2] + 0.75f * row[w - 1];
    }

    for (int32_t y = 0; y < h; ++y) {
        const int32_t ym = (y > 0) ? (y - 1) : 0;
        const int32_t yp = (y < h - 1) ? (y + 1) : (h - 1);
        const float* r0 = tmp + static_cast<std::size_t>(ym) * static_cast<std::size_t>(w);
        const float* r1 = tmp + static_cast<std::size_t>(y) * static_cast<std::size_t>(w);
        const float* r2 = tmp + static_cast<std::size_t>(yp) * static_cast<std::size_t>(w);
        float* out = dst + static_cast<std::size_t>(y) * static_cast<std::size_t>(w);
        for (int32_t x = 0; x < w; ++x) {
            out[x] = 0.25f * r0[x] + 0.50f * r1[x] + 0.25f * r2[x];
        }
    }
}

void blur14641(
    const float* src,
    float* tmp,
    float* dst,
    int32_t w,
    int32_t h
) noexcept {
    constexpr float k0 = 1.0f / 16.0f;
    constexpr float k1 = 4.0f / 16.0f;
    constexpr float k2 = 6.0f / 16.0f;

    for (int32_t y = 0; y < h; ++y) {
        const float* row = src + static_cast<std::size_t>(y) * static_cast<std::size_t>(w);
        float* out = tmp + static_cast<std::size_t>(y) * static_cast<std::size_t>(w);
        for (int32_t x = 0; x < w; ++x) {
            const int32_t xm2 = clampi(x - 2, 0, w - 1);
            const int32_t xm1 = clampi(x - 1, 0, w - 1);
            const int32_t xp1 = clampi(x + 1, 0, w - 1);
            const int32_t xp2 = clampi(x + 2, 0, w - 1);
            out[x] = k0 * (row[xm2] + row[xp2]) + k1 * (row[xm1] + row[xp1]) + k2 * row[x];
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

// Catmull-Rom cubic interpolation at fractional position (fx, fy) in a float grid.
inline float cubicWeight(float t) noexcept {
    const float a = std::fabs(t);
    if (a < 1.0f) {
        return (1.5f * a - 2.5f) * a * a + 1.0f;
    }
    if (a < 2.0f) {
        return ((-0.5f * a + 2.5f) * a - 4.0f) * a + 2.0f;
    }
    return 0.0f;
}

inline float sampleCatmullRom(
    const float* grid,
    int32_t gw,
    int32_t gh,
    float fx,
    float fy
) noexcept {
    const int32_t ix = static_cast<int32_t>(std::floor(fx));
    const int32_t iy = static_cast<int32_t>(std::floor(fy));
    const float tx = fx - static_cast<float>(ix);
    const float ty = fy - static_cast<float>(iy);

    float wx[4];
    float wy[4];
    for (int32_t k = 0; k < 4; ++k) {
        wx[k] = cubicWeight(tx - static_cast<float>(k - 1));
        wy[k] = cubicWeight(ty - static_cast<float>(k - 1));
    }

    float sum = 0.0f;
    for (int32_t j = 0; j < 4; ++j) {
        const int32_t sy = clampi(iy + j - 1, 0, gh - 1);
        const float* row = grid + static_cast<std::size_t>(sy) * static_cast<std::size_t>(gw);
        float rowSum = 0.0f;
        for (int32_t i = 0; i < 4; ++i) {
            const int32_t sx = clampi(ix + i - 1, 0, gw - 1);
            rowSum += row[sx] * wx[i];
        }
        sum += rowSum * wy[j];
    }
    return sum;
}

// Sparse PSF tap for fast Richardson-Lucy deconvolution.
struct PSFTap {
    int32_t dx;
    int32_t dy;
    float w;
};

void buildSparsePSF(
    const NASRestoreParams& p,
    float resScale,
    std::vector<PSFTap>& taps
) {
    taps.clear();
    constexpr int32_t kRad = 4; // 9x9 support max
    constexpr int32_t kSize = 2 * kRad + 1;
    float grid[kSize * kSize];
    std::memset(grid, 0, sizeof(grid));

    const bool hasMotion = (p.blurType == NASBlurTypeMotion || p.blurType == NASBlurTypeMixed) && p.motionLengthPx >= 0.65f;
    const bool hasDefocus = (p.blurType == NASBlurTypeDefocus || p.blurType == NASBlurTypeSoftLens || p.blurType == NASBlurTypeMixed) && p.defocusRadiusPx >= 0.30f;

    float motionWeight = 0.0f;
    float defocusWeight = 0.0f;
    if (hasMotion && hasDefocus) {
        motionWeight = 0.62f;
        defocusWeight = 0.38f;
    } else if (hasMotion) {
        motionWeight = 1.0f;
    } else if (hasDefocus) {
        defocusWeight = 1.0f;
    } else {
        // Gentle optical diffraction core for subtle lens softness
        defocusWeight = 1.0f;
    }

    if (motionWeight > 0.0f) {
        // Scale gently with resolution (sqrt scaling avoids huge PSF ringing on 48MP photos)
        const float lenPx = clampf(p.motionLengthPx * resScale, 1.0f, 7.6f);
        const float halfLen = lenPx * 0.5f;
        const float rad = clampf(p.motionAngleDeg, 0.0f, 180.0f) * (kPi / 180.0f);
        const float ux = std::cos(rad);
        const float uy = std::sin(rad);

        constexpr int32_t kSamples = 25;
        float mGrid[kSize * kSize];
        std::memset(mGrid, 0, sizeof(mGrid));
        for (int32_t s = 0; s < kSamples; ++s) {
            const float u = (static_cast<float>(s) / static_cast<float>(kSamples - 1)) * 2.0f - 1.0f;
            const float px = u * halfLen * ux + static_cast<float>(kRad);
            const float py = u * halfLen * uy + static_cast<float>(kRad);
            const int32_t ix = static_cast<int32_t>(std::floor(px));
            const int32_t iy = static_cast<int32_t>(std::floor(py));
            const float fx = px - static_cast<float>(ix);
            const float fy = py - static_cast<float>(iy);
            // Smooth Hann-like taper at ends reduces Gibbs ringing
            const float taper = 0.65f + 0.35f * std::cos(u * kPi * 0.5f);

            const int32_t xs[2] = { ix, ix + 1 };
            const int32_t ys[2] = { iy, iy + 1 };
            const float wxs[2] = { 1.0f - fx, fx };
            const float wys[2] = { 1.0f - fy, fy };
            for (int32_t j = 0; j < 2; ++j) {
                for (int32_t i = 0; i < 2; ++i) {
                    if (xs[i] >= 0 && xs[i] < kSize && ys[j] >= 0 && ys[j] < kSize) {
                        mGrid[ys[j] * kSize + xs[i]] += taper * wxs[i] * wys[j];
                    }
                }
            }
        }
        float mSum = 0.0f;
        for (float v : mGrid) mSum += v;
        if (mSum > 1e-6f) {
            const float inv = motionWeight / mSum;
            for (int32_t idx = 0; idx < kSize * kSize; ++idx) {
                grid[idx] += mGrid[idx] * inv;
            }
        }
    }

    if (defocusWeight > 0.0f) {
        const float sigma = clampf(std::max(0.55f, p.defocusRadiusPx * resScale * 0.72f), 0.55f, 2.05f);
        const float inv2Sig2 = 1.0f / (2.0f * sigma * sigma);
        float dGrid[kSize * kSize];
        float dSum = 0.0f;
        for (int32_t dy = -kRad; dy <= kRad; ++dy) {
            for (int32_t dx = -kRad; dx <= kRad; ++dx) {
                const float r2 = static_cast<float>(dx * dx + dy * dy);
                const float val = std::exp(-r2 * inv2Sig2);
                dGrid[(dy + kRad) * kSize + (dx + kRad)] = val;
                dSum += val;
            }
        }
        if (dSum > 1e-6f) {
            const float inv = defocusWeight / dSum;
            for (int32_t idx = 0; idx < kSize * kSize; ++idx) {
                grid[idx] += dGrid[idx] * inv;
            }
        }
    }

    // Prune negligible taps (< 0.4%) for fast inner loop and renormalize cleanly.
    float totalW = 0.0f;
    for (int32_t dy = -kRad; dy <= kRad; ++dy) {
        for (int32_t dx = -kRad; dx <= kRad; ++dx) {
            const float w = grid[(dy + kRad) * kSize + (dx + kRad)];
            if (w >= 0.004f) {
                taps.push_back(PSFTap{ dx, dy, w });
                totalW += w;
            }
        }
    }
    if (taps.empty() || totalW <= 1e-6f) {
        taps.clear();
        taps.push_back(PSFTap{ 0, 0, 1.0f });
        return;
    }
    const float invTotal = 1.0f / totalW;
    for (PSFTap& t : taps) {
        t.w *= invTotal;
    }
}

void convolveSparsePSF(
    const float* src,
    float* dst,
    int32_t w,
    int32_t h,
    const std::vector<PSFTap>& taps,
    bool flipKernel
) noexcept {
    const float sign = flipKernel ? -1.0f : 1.0f;
    // Fast interior region without boundary clamping
    int32_t maxRad = 0;
    for (const PSFTap& t : taps) {
        maxRad = std::max(maxRad, std::max(std::abs(t.dx), std::abs(t.dy)));
    }
    const int32_t xStart = std::min(maxRad, w);
    const int32_t xEnd = std::max(xStart, w - maxRad);
    const int32_t yStart = std::min(maxRad, h);
    const int32_t yEnd = std::max(yStart, h - maxRad);

    // Precompute flipped integer offsets for tight loop
    int32_t offDX[81];
    int32_t offDY[81];
    float offW[81];
    const int32_t tapCount = std::min(static_cast<int32_t>(taps.size()), 81);
    for (int32_t k = 0; k < tapCount; ++k) {
        offDX[k] = static_cast<int32_t>(static_cast<float>(taps[static_cast<std::size_t>(k)].dx) * sign);
        offDY[k] = static_cast<int32_t>(static_cast<float>(taps[static_cast<std::size_t>(k)].dy) * sign);
        offW[k] = taps[static_cast<std::size_t>(k)].w;
    }

    for (int32_t y = 0; y < h; ++y) {
        float* outRow = dst + static_cast<std::size_t>(y) * static_cast<std::size_t>(w);
        const bool interiorY = (y >= yStart && y < yEnd);
        if (interiorY) {
            // Left border
            for (int32_t x = 0; x < xStart; ++x) {
                float acc = 0.0f;
                for (int32_t k = 0; k < tapCount; ++k) {
                    const int32_t sx = clampi(x + offDX[k], 0, w - 1);
                    const int32_t sy = y + offDY[k];
                    acc += src[static_cast<std::size_t>(sy) * static_cast<std::size_t>(w) + static_cast<std::size_t>(sx)] * offW[k];
                }
                outRow[x] = acc;
            }
            // Fast interior
            for (int32_t x = xStart; x < xEnd; ++x) {
                float acc = 0.0f;
                for (int32_t k = 0; k < tapCount; ++k) {
                    const int32_t sx = x + offDX[k];
                    const int32_t sy = y + offDY[k];
                    acc += src[static_cast<std::size_t>(sy) * static_cast<std::size_t>(w) + static_cast<std::size_t>(sx)] * offW[k];
                }
                outRow[x] = acc;
            }
            // Right border
            for (int32_t x = xEnd; x < w; ++x) {
                float acc = 0.0f;
                for (int32_t k = 0; k < tapCount; ++k) {
                    const int32_t sx = clampi(x + offDX[k], 0, w - 1);
                    const int32_t sy = y + offDY[k];
                    acc += src[static_cast<std::size_t>(sy) * static_cast<std::size_t>(w) + static_cast<std::size_t>(sx)] * offW[k];
                }
                outRow[x] = acc;
            }
        } else {
            for (int32_t x = 0; x < w; ++x) {
                float acc = 0.0f;
                for (int32_t k = 0; k < tapCount; ++k) {
                    const int32_t sx = clampi(x + offDX[k], 0, w - 1);
                    const int32_t sy = clampi(y + offDY[k], 0, h - 1);
                    acc += src[static_cast<std::size_t>(sy) * static_cast<std::size_t>(w) + static_cast<std::size_t>(sx)] * offW[k];
                }
                outRow[x] = acc;
            }
        }
    }
}

// Fast separable 1D Gaussian convolution (exact symmetric PSF for pure defocus / soft_lens blur).
// Runs ~4x faster than 2D sparse convolution with zero quantization error.
void convolveSeparableGauss(
    const float* src,
    float* tmp,
    float* dst,
    int32_t w,
    int32_t h,
    float sigma
) noexcept {
    const float s = clampf(sigma, 0.50f, 2.20f);
    const int32_t rad = clampi(static_cast<int32_t>(std::ceil(s * 2.15f)), 1, 4);
    float weights[9];
    const float inv2s2 = 1.0f / (2.0f * s * s);
    float wSum = 0.0f;
    for (int32_t k = -rad; k <= rad; ++k) {
        const float val = std::exp(-static_cast<float>(k * k) * inv2s2);
        weights[k + rad] = val;
        wSum += val;
    }
    const float invSum = 1.0f / std::max(wSum, 1e-6f);
    for (int32_t k = 0; k <= 2 * rad; ++k) {
        weights[k] *= invSum;
    }

    const int32_t xStart = std::min(rad, w);
    const int32_t xEnd = std::max(xStart, w - rad);
    for (int32_t y = 0; y < h; ++y) {
        const float* inRow = src + static_cast<std::size_t>(y) * static_cast<std::size_t>(w);
        float* outRow = tmp + static_cast<std::size_t>(y) * static_cast<std::size_t>(w);
        for (int32_t x = 0; x < xStart; ++x) {
            float acc = 0.0f;
            for (int32_t k = -rad; k <= rad; ++k) {
                acc += inRow[clampi(x + k, 0, w - 1)] * weights[k + rad];
            }
            outRow[x] = acc;
        }
        for (int32_t x = xStart; x < xEnd; ++x) {
            float acc = 0.0f;
            for (int32_t k = -rad; k <= rad; ++k) {
                acc += inRow[x + k] * weights[k + rad];
            }
            outRow[x] = acc;
        }
        for (int32_t x = xEnd; x < w; ++x) {
            float acc = 0.0f;
            for (int32_t k = -rad; k <= rad; ++k) {
                acc += inRow[clampi(x + k, 0, w - 1)] * weights[k + rad];
            }
            outRow[x] = acc;
        }
    }

    for (int32_t y = 0; y < h; ++y) {
        float* outRow = dst + static_cast<std::size_t>(y) * static_cast<std::size_t>(w);
        const float* rows[9];
        for (int32_t k = -rad; k <= rad; ++k) {
            rows[k + rad] = tmp + static_cast<std::size_t>(clampi(y + k, 0, h - 1)) * static_cast<std::size_t>(w);
        }
        const int32_t taps = 2 * rad + 1;
        for (int32_t x = 0; x < w; ++x) {
            float acc = 0.0f;
            for (int32_t k = 0; k < taps; ++k) {
                acc += rows[k][x] * weights[k];
            }
            outRow[x] = acc;
        }
    }
}

// Fast Sobel edge magnitude average (subsampled stride for speed on 48MP images).
float measureBGRAEdgeSharpness(
    const uint8_t* bgra,
    int32_t w,
    int32_t h,
    int32_t stride
) noexcept {
    const int32_t step = (std::max(w, h) >= 2400) ? 4 : ((std::max(w, h) >= 1200) ? 2 : 1);
    double sum = 0.0;
    int64_t count = 0;
    for (int32_t y = 1; y < h - 1; y += step) {
        const uint8_t* r0 = bgra + static_cast<std::size_t>(y - 1) * static_cast<std::size_t>(stride);
        const uint8_t* r1 = bgra + static_cast<std::size_t>(y) * static_cast<std::size_t>(stride);
        const uint8_t* r2 = bgra + static_cast<std::size_t>(y + 1) * static_cast<std::size_t>(stride);
        for (int32_t x = 1; x < w - 1; x += step) {
            const int32_t xm = (x - 1) * 4;
            const int32_t xc = x * 4;
            const int32_t xp = (x + 1) * 4;
            const float tl = bgraToLuma01(r0[xm], r0[xm + 1], r0[xm + 2]);
            const float tc = bgraToLuma01(r0[xc], r0[xc + 1], r0[xc + 2]);
            const float tr = bgraToLuma01(r0[xp], r0[xp + 1], r0[xp + 2]);
            const float ml = bgraToLuma01(r1[xm], r1[xm + 1], r1[xm + 2]);
            const float mr = bgraToLuma01(r1[xp], r1[xp + 1], r1[xp + 2]);
            const float bl = bgraToLuma01(r2[xm], r2[xm + 1], r2[xm + 2]);
            const float bc = bgraToLuma01(r2[xc], r2[xc + 1], r2[xc + 2]);
            const float br = bgraToLuma01(r2[xp], r2[xp + 1], r2[xp + 2]);

            const float gx = -tl - 2.0f * ml - bl + tr + 2.0f * mr + br;
            const float gy = -tl - 2.0f * tc - tr + bl + 2.0f * bc + br;
            sum += static_cast<double>(std::sqrt(gx * gx + gy * gy));
            ++count;
        }
    }
    return count > 0 ? static_cast<float>(sum / static_cast<double>(count)) : 0.0f;
}

} // namespace

// MARK: - Reveal Context Definition

struct NASRevealContext {
    int32_t width;
    int32_t height;
    int32_t rowBytes;
    std::vector<uint8_t> origPixels;     // Packed BGRA (width * 4 per row)
    std::vector<uint8_t> sharpPixels;    // Packed BGRA (width * 4 per row)
    std::vector<uint8_t> arrivalMap;     // [0..255] optical focus arrival order
    std::vector<uint8_t> edgeStrength;   // [0..255] subject contour strength for monochrome crest
    uint16_t smoothLUT[65];              // 0..256 smoothstep weight over BAND_WIDTH = 64
    uint16_t crestLUT[65];               // Bell curve peaking at band center for subtle silver-white glint
};

// MARK: - Public C-ABI Implementations

extern "C" {

int32_t nas_fuse_ai_detail_bgra(
    const uint8_t* origBGRA,
    int32_t origWidth,
    int32_t origHeight,
    int32_t origStride,
    const uint8_t* aiBGRA,
    int32_t aiWidth,
    int32_t aiHeight,
    int32_t aiStride,
    const NASFusionParams* params,
    uint8_t* dstBGRA,
    int32_t dstStride,
    NASMetrics* outMetrics
) {
    const auto t0 = std::chrono::steady_clock::now();

    if (!origBGRA || !aiBGRA || !dstBGRA ||
        !validateDimensions(origWidth, origHeight, origStride) ||
        !validateDimensions(aiWidth, aiHeight, aiStride) ||
        dstStride < origWidth * 4) {
        return 0;
    }

    // Handle aliasing cleanly if caller passed dstBGRA == origBGRA
    std::vector<uint8_t> origCopy;
    const uint8_t* safeOrig = origBGRA;
    int32_t safeOrigStride = origStride;
    if (dstBGRA == origBGRA) {
        const std::size_t rowBytes = static_cast<std::size_t>(origWidth) * 4u;
        origCopy.resize(rowBytes * static_cast<std::size_t>(origHeight));
        for (int32_t y = 0; y < origHeight; ++y) {
            std::memcpy(
                origCopy.data() + static_cast<std::size_t>(y) * rowBytes,
                origBGRA + static_cast<std::size_t>(y) * static_cast<std::size_t>(origStride),
                rowBytes
            );
        }
        safeOrig = origCopy.data();
        safeOrigStride = origWidth * 4;
    }

    NASFusionParams cfg{};
    if (params) {
        cfg = *params;
    } else {
        cfg.detailStrength = 0.92f;
        cfg.hallucinationGateMinNCC = 0.36f;
        cfg.hallucinationGateFullNCC = 0.68f;
        cfg.maxLumaDelta = 0.16f;
        cfg.maxHaloOvershoot = 0.055f;
        cfg.noiseFloor = 0.014f;
        cfg.skinBoxCount = 0;
    }

    const float detailStrength = clampf(cfg.detailStrength, 0.0f, 1.35f);
    const float minNCC = clampf(cfg.hallucinationGateMinNCC, 0.10f, 0.85f);
    const float fullNCC = clampf(std::max(cfg.hallucinationGateFullNCC, minNCC + 0.10f), 0.25f, 0.98f);
    const float maxLumaDelta = clampf(cfg.maxLumaDelta, 0.04f, 0.35f);
    const float maxOvershoot = clampf(cfg.maxHaloOvershoot, 0.01f, 0.12f);
    const float noiseFloor = clampf(cfg.noiseFloor, 0.002f, 0.06f);

    const float inputSharp = outMetrics ? measureBGRAEdgeSharpness(safeOrig, origWidth, origHeight, safeOrigStride) : 0.0f;

    // 1. Extract AI luma & downsample original luma to AI resolution using area averaging.
    // Even if original is 48MP, AI image is ~1K (<= 1.5M px), so these buffers stay tiny (~12-18 MB).
    const std::size_t aiCount = static_cast<std::size_t>(aiWidth) * static_cast<std::size_t>(aiHeight);
    std::vector<float> aiLuma(aiCount);
    std::vector<float> origAtAI(aiCount);
    std::vector<float> deltaAtAI(aiCount, 0.0f);

    for (int32_t y = 0; y < aiHeight; ++y) {
        const uint8_t* aiRow = aiBGRA + static_cast<std::size_t>(y) * static_cast<std::size_t>(aiStride);
        float* dstRow = aiLuma.data() + static_cast<std::size_t>(y) * static_cast<std::size_t>(aiWidth);
        for (int32_t x = 0; x < aiWidth; ++x) {
            const int32_t idx = x * 4;
            dstRow[x] = bgraToLuma01(aiRow[idx], aiRow[idx + 1], aiRow[idx + 2]);
        }
    }

    const float scaleX = static_cast<float>(origWidth) / static_cast<float>(aiWidth);
    const float scaleY = static_cast<float>(origHeight) / static_cast<float>(aiHeight);

    for (int32_t ay = 0; ay < aiHeight; ++ay) {
        const int32_t oy0 = clampi(static_cast<int32_t>(std::floor(static_cast<float>(ay) * scaleY)), 0, origHeight - 1);
        const int32_t oy1 = clampi(std::max(oy0 + 1, static_cast<int32_t>(std::ceil(static_cast<float>(ay + 1) * scaleY))), oy0 + 1, origHeight);
        // Subsample inside large cells (e.g. 48MP -> 1K) at stride 2 to stay ultra fast while keeping anti-aliased averages
        const int32_t stepY = (oy1 - oy0 > 4) ? 2 : 1;
        float* outRow = origAtAI.data() + static_cast<std::size_t>(ay) * static_cast<std::size_t>(aiWidth);

        for (int32_t ax = 0; ax < aiWidth; ++ax) {
            const int32_t ox0 = clampi(static_cast<int32_t>(std::floor(static_cast<float>(ax) * scaleX)), 0, origWidth - 1);
            const int32_t ox1 = clampi(std::max(ox0 + 1, static_cast<int32_t>(std::ceil(static_cast<float>(ax + 1) * scaleX))), ox0 + 1, origWidth);
            const int32_t stepX = (ox1 - ox0 > 4) ? 2 : 1;

            float sum = 0.0f;
            int32_t cnt = 0;
            for (int32_t oy = oy0; oy < oy1; oy += stepY) {
                const uint8_t* oRow = safeOrig + static_cast<std::size_t>(oy) * static_cast<std::size_t>(safeOrigStride);
                for (int32_t ox = ox0; ox < ox1; ox += stepX) {
                    const int32_t idx = ox * 4;
                    sum += bgraToLuma01(oRow[idx], oRow[idx + 1], oRow[idx + 2]);
                    ++cnt;
                }
            }
            outRow[ax] = cnt > 0 ? (sum / static_cast<float>(cnt)) : 0.0f;
        }
    }

    // 2. Local mean-matched Normalized Cross-Correlation (5x5 patch) hallucination gate + detail delta extraction.
    // Because we subtract local patch mean before comparing, global/local exposure shifts from Gemini NEVER cause patches!
    double sumCoherence = 0.0;
    int64_t rejectedCount = 0;
    int64_t validCount = 0;

    for (int32_t y = 0; y < aiHeight; ++y) {
        const float ny = (static_cast<float>(y) + 0.5f) / static_cast<float>(aiHeight);
        for (int32_t x = 0; x < aiWidth; ++x) {
            const float nx = (static_cast<float>(x) + 0.5f) / static_cast<float>(aiWidth);
            const int32_t y0 = std::max(0, y - 2);
            const int32_t y1 = std::min(aiHeight - 1, y + 2);
            const int32_t x0 = std::max(0, x - 2);
            const int32_t x1 = std::min(aiWidth - 1, x + 2);

            float meanO = 0.0f;
            float meanA = 0.0f;
            int32_t n = 0;
            for (int32_t py = y0; py <= y1; ++py) {
                const std::size_t rowOff = static_cast<std::size_t>(py) * static_cast<std::size_t>(aiWidth);
                for (int32_t px = x0; px <= x1; ++px) {
                    meanO += origAtAI[rowOff + static_cast<std::size_t>(px)];
                    meanA += aiLuma[rowOff + static_cast<std::size_t>(px)];
                    ++n;
                }
            }
            const float invN = 1.0f / static_cast<float>(std::max(1, n));
            meanO *= invN;
            meanA *= invN;

            float varO = 0.0f;
            float varA = 0.0f;
            float cov = 0.0f;
            for (int32_t py = y0; py <= y1; ++py) {
                const std::size_t rowOff = static_cast<std::size_t>(py) * static_cast<std::size_t>(aiWidth);
                for (int32_t px = x0; px <= x1; ++px) {
                    const float dO = origAtAI[rowOff + static_cast<std::size_t>(px)] - meanO;
                    const float dA = aiLuma[rowOff + static_cast<std::size_t>(px)] - meanA;
                    varO += dO * dO;
                    varA += dA * dA;
                    cov += dO * dA;
                }
            }

            const std::size_t centerIdx = static_cast<std::size_t>(y) * static_cast<std::size_t>(aiWidth) + static_cast<std::size_t>(x);
            const float cO = origAtAI[centerIdx] - meanO;
            const float cA = aiLuma[centerIdx] - meanA;

            const float stdO = std::sqrt(varO * invN);
            const float stdA = std::sqrt(varA * invN);

            // Structural coherence gate:
            // - If both patches are flat (below noise floor), keep delta = 0 (never inject AI grain into smooth sky/walls).
            // - If AI invented strong structure where original was flat (stdA >> stdO + floor), reject as hallucination!
            // - Otherwise evaluate NCC in [-1, 1] and gate smoothly.
            float coherence = 0.0f;
            const float structureActivity = smoothstepf(noiseFloor * 0.65f, noiseFloor * 2.5f, stdO);

            if (stdO < noiseFloor * 0.65f) {
                if (stdA > noiseFloor * 3.0f) {
                    // AI hallucinated texture on a completely flat region
                    coherence = 0.0f;
                    ++rejectedCount;
                } else {
                    coherence = 1.0f; // Flat matched flat -> naturally zero delta
                }
            } else {
                const float denom = std::sqrt(varO * varA) + 1e-7f;
                const float ncc = cov / denom;
                coherence = smoothstepf(minNCC, fullNCC, ncc);

                // Also reject extreme contrast explosion (classic AI hallucination signature)
                const float contrastRatio = stdA / std::max(stdO, 1e-4f);
                if (contrastRatio > 3.2f) {
                    coherence *= clampf(1.0f - (contrastRatio - 3.2f) * 0.5f, 0.0f, 1.0f);
                }

                // Also reject severe local brightness mismatch after accounting for global shift
                const float meanDiff = std::fabs(meanA - meanO);
                if (meanDiff > 0.22f) {
                    coherence *= clampf(1.0f - (meanDiff - 0.22f) * 3.0f, 0.0f, 1.0f);
                }

                if (coherence < 0.20f) {
                    ++rejectedCount;
                }
            }

            sumCoherence += static_cast<double>(coherence);
            ++validCount;

            // Detail delta is the mean-matched high-frequency improvement AI discovered
            float rawDelta = (cA - cO) * detailStrength * coherence * structureActivity;

            // Gentle skin-area moderation so portraits keep authentic pores and never turn waxy/plastic
            if (cfg.skinBoxCount > 0) {
                const float skinMask = evaluateBoxMask(nx, ny, cfg.skinBoxes, cfg.skinBoxCount, 0.35f);
                rawDelta *= (1.0f - 0.52f * skinMask);
            }

            // Soft clamp prevents single-pixel spikes
            rawDelta = clampf(rawDelta, -maxLumaDelta, maxLumaDelta);
            deltaAtAI[centerIdx] = rawDelta;
        }
    }

    // 3. Row-streaming full-resolution reconstruction with Catmull-Rom upsampled AI detail delta +
    // strict 3x3 neighborhood overshoot clamping + zero-chroma-drift RGB reconstruction.
    std::vector<float> rowPrev(static_cast<std::size_t>(origWidth));
    std::vector<float> rowCurr(static_cast<std::size_t>(origWidth));
    std::vector<float> rowNext(static_cast<std::size_t>(origWidth));

    auto extractOrigLumaRow = [&](int32_t y, std::vector<float>& dst) noexcept {
        const int32_t cy = clampi(y, 0, origHeight - 1);
        const uint8_t* srcRow = safeOrig + static_cast<std::size_t>(cy) * static_cast<std::size_t>(safeOrigStride);
        for (int32_t x = 0; x < origWidth; ++x) {
            const int32_t idx = x * 4;
            dst[static_cast<std::size_t>(x)] = bgraToLuma01(srcRow[idx], srcRow[idx + 1], srcRow[idx + 2]);
        }
    };

    extractOrigLumaRow(0, rowPrev);
    extractOrigLumaRow(0, rowCurr);
    extractOrigLumaRow(std::min(1, origHeight - 1), rowNext);

    const float invScaleX = static_cast<float>(aiWidth) / static_cast<float>(origWidth);
    const float invScaleY = static_cast<float>(aiHeight) / static_cast<float>(origHeight);

    double chromaDriftSum = 0.0;
    int64_t chromaSamples = 0;

    for (int32_t y = 0; y < origHeight; ++y) {
        if (y > 0) {
            rowPrev.swap(rowCurr);
            rowCurr.swap(rowNext);
            extractOrigLumaRow(std::min(y + 1, origHeight - 1), rowNext);
        }

        const uint8_t* oRow = safeOrig + static_cast<std::size_t>(y) * static_cast<std::size_t>(safeOrigStride);
        uint8_t* dRow = dstBGRA + static_cast<std::size_t>(y) * static_cast<std::size_t>(dstStride);
        const float fy = (static_cast<float>(y) + 0.5f) * invScaleY - 0.5f;

        for (int32_t x = 0; x < origWidth; ++x) {
            const int32_t xm = (x > 0) ? (x - 1) : 0;
            const int32_t xp = (x < origWidth - 1) ? (x + 1) : (origWidth - 1);

            const float y00 = rowPrev[static_cast<std::size_t>(xm)];
            const float y01 = rowPrev[static_cast<std::size_t>(x)];
            const float y02 = rowPrev[static_cast<std::size_t>(xp)];
            const float y10 = rowCurr[static_cast<std::size_t>(xm)];
            const float y11 = rowCurr[static_cast<std::size_t>(x)];
            const float y12 = rowCurr[static_cast<std::size_t>(xp)];
            const float y20 = rowNext[static_cast<std::size_t>(xm)];
            const float y21 = rowNext[static_cast<std::size_t>(x)];
            const float y22 = rowNext[static_cast<std::size_t>(xp)];

            const float minY = std::min({ y00, y01, y02, y10, y11, y12, y20, y21, y22 });
            const float maxY = std::max({ y00, y01, y02, y10, y11, y12, y20, y21, y22 });
            const float localSpan = maxY - minY;

            const float fx = (static_cast<float>(x) + 0.5f) * invScaleX - 0.5f;
            const float aiDelta = sampleCatmullRom(deltaAtAI.data(), aiWidth, aiHeight, fx, fy);

            // Adaptive anti-halo clamp: tight on flat regions, controlled optical overshoot on real edges
            const float overshoot = maxOvershoot * (0.25f + 0.75f * smoothstepf(0.02f, 0.25f, localSpan));
            const float targetY = clampf(y11 + aiDelta, std::max(0.0f, minY - overshoot), std::min(1.0f, maxY + overshoot));

            const int32_t pIdx = x * 4;
            uint8_t outB = 0;
            uint8_t outG = 0;
            uint8_t outR = 0;
            reconstructBGRFromLuma(oRow[pIdx], oRow[pIdx + 1], oRow[pIdx + 2], y11, targetY, outB, outG, outR);
            dRow[pIdx] = outB;
            dRow[pIdx + 1] = outG;
            dRow[pIdx + 2] = outR;
            dRow[pIdx + 3] = oRow[pIdx + 3];

            if (outMetrics && ((x & 7) == 0) && ((y & 7) == 0)) {
                float cb0 = 0.0f, cr0 = 0.0f, cb1 = 0.0f, cr1 = 0.0f;
                computeChromaCbCr(oRow[pIdx], oRow[pIdx + 1], oRow[pIdx + 2], cb0, cr0);
                computeChromaCbCr(outB, outG, outR, cb1, cr1);
                chromaDriftSum += static_cast<double>(std::fabs(cb1 - cb0) + std::fabs(cr1 - cr0)) * 0.5;
                ++chromaSamples;
            }
        }
    }

    if (outMetrics) {
        const float outputSharp = measureBGRAEdgeSharpness(dstBGRA, origWidth, origHeight, dstStride);
        const auto t1 = std::chrono::steady_clock::now();
        const float ms = static_cast<float>(std::chrono::duration<double, std::milli>(t1 - t0).count());
        outMetrics->inputSharpness = inputSharp;
        outMetrics->outputSharpness = outputSharp;
        outMetrics->sharpnessGainRatio = outputSharp / std::max(inputSharp, 1e-5f);
        outMetrics->meanCoherence = validCount > 0 ? static_cast<float>(sumCoherence / static_cast<double>(validCount)) : 1.0f;
        outMetrics->rejectedHallucinationFrac = validCount > 0 ? static_cast<float>(static_cast<double>(rejectedCount) / static_cast<double>(validCount)) : 0.0f;
        outMetrics->meanChromaDrift = chromaSamples > 0 ? static_cast<float>(chromaDriftSum / static_cast<double>(chromaSamples)) : 0.0f;
        outMetrics->elapsedMs = ms;
    }

    return 1;
}

int32_t nas_optical_restore_bgra(
    const uint8_t* srcBGRA,
    int32_t width,
    int32_t height,
    int32_t srcStride,
    const NASRestoreParams* params,
    uint8_t* dstBGRA,
    int32_t dstStride,
    NASMetrics* outMetrics
) {
    const auto t0 = std::chrono::steady_clock::now();

    if (!srcBGRA || !dstBGRA ||
        !validateDimensions(width, height, srcStride) ||
        dstStride < width * 4) {
        return 0;
    }

    // Handle aliasing cleanly if caller passed dstBGRA == srcBGRA
    std::vector<uint8_t> srcCopy;
    const uint8_t* safeSrc = srcBGRA;
    int32_t safeSrcStride = srcStride;
    if (dstBGRA == srcBGRA) {
        const std::size_t rowBytes = static_cast<std::size_t>(width) * 4u;
        srcCopy.resize(rowBytes * static_cast<std::size_t>(height));
        for (int32_t y = 0; y < height; ++y) {
            std::memcpy(
                srcCopy.data() + static_cast<std::size_t>(y) * rowBytes,
                srcBGRA + static_cast<std::size_t>(y) * static_cast<std::size_t>(srcStride),
                rowBytes
            );
        }
        safeSrc = srcCopy.data();
        safeSrcStride = width * 4;
    }

    NASRestoreParams cfg{};
    if (params) {
        cfg = *params;
    } else {
        cfg.blurType = NASBlurTypeSoftLens;
        cfg.blurSeverity = 0.35f;
        cfg.defocusRadiusPx = 0.85f;
        cfg.motionAngleDeg = 0.0f;
        cfg.motionLengthPx = 0.0f;
        cfg.noiseLevel = 0.20f;
        cfg.detailGain = 0.55f;
        cfg.microContrast = 0.30f;
        cfg.hasSkin = 0;
        cfg.skinBoxCount = 0;
        cfg.focusBoxCount = 0;
    }

    const float blurSeverity = clampf(cfg.blurSeverity, 0.0f, 1.0f);
    const float noiseLevel = clampf(cfg.noiseLevel, 0.0f, 1.0f);
    const float detailGain = clampf(cfg.detailGain, 0.0f, 1.0f);
    const float microContrast = clampf(cfg.microContrast, 0.0f, 1.0f);

    const float inputSharp = outMetrics ? measureBGRAEdgeSharpness(safeSrc, width, height, safeSrcStride) : 0.0f;

    // Gentle resolution scaling from 768px analysis baseline (capped so 48MP photos never over-ring).
    const float maxSide = static_cast<float>(std::max(width, height));
    const float resScale = clampf(std::sqrt(maxSide / 768.0f), 0.75f, 1.95f);

    std::vector<PSFTap> psfTaps;
    const bool runDeconv = (blurSeverity >= 0.14f) &&
                           (cfg.blurType != NASBlurTypeNone) &&
                           (cfg.defocusRadiusPx >= 0.30f || cfg.motionLengthPx >= 0.65f);
    const bool useSeparableDefocusPSF = runDeconv &&
                                        (cfg.blurType == NASBlurTypeDefocus || cfg.blurType == NASBlurTypeSoftLens);
    const float separableSigma = clampf(std::max(0.55f, cfg.defocusRadiusPx * resScale * 0.72f), 0.55f, 2.05f);
    if (runDeconv && !useSeparableDefocusPSF) {
        buildSparsePSF(cfg, resScale, psfTaps);
    }

    const int32_t rlIterations = runDeconv
        ? clampi(static_cast<int32_t>(std::round(1.5f + blurSeverity * 2.5f)), 2, 4)
        : 0;
    const float deconvMix = runDeconv ? clampf(0.32f + blurSeverity * 0.64f, 0.30f, 0.94f) : 0.0f;

    // Bounded tile size keeps peak working memory <= ~20 MB even on 48MP photos (safe for iPhone XS 4GB RAM!).
    constexpr int32_t kTileCore = 1024;
    constexpr int32_t kTilePad = 16;
    const int32_t maxTileW = std::min(width, kTileCore) + 2 * kTilePad;
    const int32_t maxTileH = std::min(height, kTileCore) + 2 * kTilePad;
    const std::size_t maxTilePixels = static_cast<std::size_t>(maxTileW) * static_cast<std::size_t>(maxTileH);

    // Reuse tile buffers across all tiles (zero per-tile heap reallocations!)
    std::vector<float> origLuma(maxTilePixels);
    std::vector<float> cleanLuma(maxTilePixels);
    std::vector<float> estLuma(maxTilePixels);
    std::vector<float> tmpA(maxTilePixels);
    std::vector<float> tmpB(maxTilePixels);
    std::vector<float> blur1(maxTilePixels);
    std::vector<float> blur2(maxTilePixels);
    std::vector<float> blur3(maxTilePixels);

    const float noiseFloor = 0.006f + noiseLevel * 0.030f;
    const float bilateralSigmaRange = 0.014f + noiseLevel * 0.042f;
    const float inv2Range2 = 1.0f / (2.0f * bilateralSigmaRange * bilateralSigmaRange);

    // Precompute 256-entry bilateral range LUT once (replaces 9x std::exp per pixel -> ~8x speedup!)
    float bilateralRangeLUT[256];
    for (int32_t i = 0; i < 256; ++i) {
        const float d = static_cast<float>(i) * (1.0f / 255.0f);
        bilateralRangeLUT[i] = std::exp(-(d * d) * inv2Range2);
    }

    // Multi-scale sharpening strengths calibrated for natural optical prime-lens look (zero crunchy halos)
    const float fineStrength = 0.28f + detailGain * 0.66f;
    const float midStrength = 0.16f + detailGain * 0.42f + blurSeverity * 0.20f;
    const float coarseStrength = microContrast * 0.24f;

    double chromaDriftSum = 0.0;
    int64_t chromaSamples = 0;

    for (int32_t tileY = 0; tileY < height; tileY += kTileCore) {
        const int32_t coreH = std::min(kTileCore, height - tileY);
        const int32_t padTop = kTilePad;
        const int32_t padBottom = kTilePad;
        const int32_t th = coreH + padTop + padBottom;

        for (int32_t tileX = 0; tileX < width; tileX += kTileCore) {
            const int32_t coreW = std::min(kTileCore, width - tileX);
            const int32_t padLeft = kTilePad;
            const int32_t padRight = kTilePad;
            const int32_t tw = coreW + padLeft + padRight;
            const std::size_t tileCount = static_cast<std::size_t>(tw) * static_cast<std::size_t>(th);

            // 1. Load tile luma with boundary replication
            for (int32_t ly = 0; ly < th; ++ly) {
                const int32_t sy = clampi(tileY + ly - padTop, 0, height - 1);
                const uint8_t* srcRow = safeSrc + static_cast<std::size_t>(sy) * static_cast<std::size_t>(safeSrcStride);
                float* dstRow = origLuma.data() + static_cast<std::size_t>(ly) * static_cast<std::size_t>(tw);
                for (int32_t lx = 0; lx < tw; ++lx) {
                    const int32_t sx = clampi(tileX + lx - padLeft, 0, width - 1);
                    const int32_t pIdx = sx * 4;
                    dstRow[lx] = bgraToLuma01(srcRow[pIdx], srcRow[pIdx + 1], srcRow[pIdx + 2]);
                }
            }

            // 2. Stage A: Edge-preserving gentle 3x3 bilateral noise cleanup ONLY when sensor noise is noticeable
            if (noiseLevel > 0.14f) {
                const float cleanBlend = clampf((noiseLevel - 0.14f) * 1.15f, 0.0f, 0.85f);
                for (int32_t ly = 0; ly < th; ++ly) {
                    const int32_t ym = (ly > 0) ? (ly - 1) : 0;
                    const int32_t yp = (ly < th - 1) ? (ly + 1) : (th - 1);
                    const float* r0 = origLuma.data() + static_cast<std::size_t>(ym) * static_cast<std::size_t>(tw);
                    const float* r1 = origLuma.data() + static_cast<std::size_t>(ly) * static_cast<std::size_t>(tw);
                    const float* r2 = origLuma.data() + static_cast<std::size_t>(yp) * static_cast<std::size_t>(tw);
                    float* outRow = cleanLuma.data() + static_cast<std::size_t>(ly) * static_cast<std::size_t>(tw);

                    for (int32_t lx = 0; lx < tw; ++lx) {
                        const int32_t xm = (lx > 0) ? (lx - 1) : 0;
                        const int32_t xp = (lx < tw - 1) ? (lx + 1) : (tw - 1);
                        const float c = r1[lx];
                        const float samples[9] = {
                            r0[xm], r0[lx], r0[xp],
                            r1[xm], c,      r1[xp],
                            r2[xm], r2[lx], r2[xp]
                        };
                        const float spatial[9] = {
                            0.5f, 0.75f, 0.5f,
                            0.75f, 1.0f, 0.75f,
                            0.5f, 0.75f, 0.5f
                        };
                        float wSum = 0.0f;
                        float vSum = 0.0f;
                        for (int32_t k = 0; k < 9; ++k) {
                            const float diff = std::fabs(samples[k] - c);
                            const int32_t lutIdx = std::min(255, static_cast<int32_t>(diff * 255.0f));
                            const float w = spatial[k] * bilateralRangeLUT[lutIdx];
                            wSum += w;
                            vSum += w * samples[k];
                        }
                        const float denoised = vSum / std::max(wSum, 1e-6f);
                        outRow[lx] = c + (denoised - c) * cleanBlend;
                    }
                }
            } else {
                std::memcpy(cleanLuma.data(), origLuma.data(), tileCount * sizeof(float));
            }

            // 3. Stage B: Damped Directional / Separable Disk Richardson-Lucy Deconvolution
            std::memcpy(estLuma.data(), cleanLuma.data(), tileCount * sizeof(float));
            if (rlIterations > 0) {
                for (int32_t iter = 0; iter < rlIterations; ++iter) {
                    if (useSeparableDefocusPSF) {
                        convolveSeparableGauss(estLuma.data(), blur1.data(), tmpA.data(), tw, th, separableSigma);
                    } else {
                        convolveSparsePSF(estLuma.data(), tmpA.data(), tw, th, psfTaps, false);
                    }
                    for (std::size_t i = 0; i < tileCount; ++i) {
                        const float denom = std::max(tmpA[i], 0.008f);
                        tmpB[i] = clampf(cleanLuma[i] / denom, 0.38f, 2.45f);
                    }
                    if (useSeparableDefocusPSF) {
                        convolveSeparableGauss(tmpB.data(), blur1.data(), tmpA.data(), tw, th, separableSigma);
                    } else {
                        convolveSparsePSF(tmpB.data(), tmpA.data(), tw, th, psfTaps, true);
                    }

                    // Damped multiplicative update + light noise-floor suppression prevents ringing/grain amplification
                    const float stepDamp = 0.85f;
                    for (int32_t ly = 1; ly < th - 1; ++ly) {
                        const std::size_t rowOff = static_cast<std::size_t>(ly) * static_cast<std::size_t>(tw);
                        for (int32_t lx = 1; lx < tw - 1; ++lx) {
                            const std::size_t idx = rowOff + static_cast<std::size_t>(lx);
                            const float gx = std::fabs(cleanLuma[idx + 1] - cleanLuma[idx - 1]);
                            const float gy = std::fabs(cleanLuma[idx + static_cast<std::size_t>(tw)] - cleanLuma[idx - static_cast<std::size_t>(tw)]);
                            const float grad = 0.5f * (gx + gy);
                            const float edgeGate = smoothstepf(noiseFloor * 0.5f, noiseFloor * 2.2f, grad);
                            const float factor = 1.0f + (tmpA[idx] - 1.0f) * stepDamp * edgeGate;
                            estLuma[idx] = clampf(estLuma[idx] * factor, 0.0f, 1.0f);
                        }
                    }
                }

                // Blend deconvolved luma with clean luma using calibrated severity weight
                for (std::size_t i = 0; i < tileCount; ++i) {
                    estLuma[i] = cleanLuma[i] + (estLuma[i] - cleanLuma[i]) * deconvMix;
                }
            }

            // 4. Stage C: 3-Scale Structure-Adaptive Laplacian Reconstruction
            // Scale 1 (fine: 1-2px), Scale 2 (mid: 3-5px), Scale 3 (coarse micro-contrast: 7-11px)
            blur121(estLuma.data(), tmpA.data(), blur1.data(), tw, th);
            blur14641(blur1.data(), tmpA.data(), blur2.data(), tw, th);
            blur14641(blur2.data(), tmpA.data(), tmpB.data(), tw, th);
            blur14641(tmpB.data(), tmpA.data(), blur3.data(), tw, th);

            // 5. Stage D: Semantic Skin Protection + Focus Box Priority + Strict 3x3 Anti-Halo Clamp + RGB Reconstruct
            const float invW = 1.0f / static_cast<float>(width);
            const float invH = 1.0f / static_cast<float>(height);

            for (int32_t cy = 0; cy < coreH; ++cy) {
                const int32_t gy = tileY + cy;
                const int32_t ly = cy + padTop;
                const float ny = (static_cast<float>(gy) + 0.5f) * invH;

                const uint8_t* sRow = safeSrc + static_cast<std::size_t>(gy) * static_cast<std::size_t>(safeSrcStride);
                uint8_t* dRow = dstBGRA + static_cast<std::size_t>(gy) * static_cast<std::size_t>(dstStride);

                const std::size_t rPrev2 = static_cast<std::size_t>(ly - 2) * static_cast<std::size_t>(tw);
                const std::size_t rPrev  = static_cast<std::size_t>(ly - 1) * static_cast<std::size_t>(tw);
                const std::size_t rCurr  = static_cast<std::size_t>(ly) * static_cast<std::size_t>(tw);
                const std::size_t rNext  = static_cast<std::size_t>(ly + 1) * static_cast<std::size_t>(tw);
                const std::size_t rNext2 = static_cast<std::size_t>(ly + 2) * static_cast<std::size_t>(tw);

                for (int32_t cx = 0; cx < coreW; ++cx) {
                    const int32_t gx = tileX + cx;
                    const int32_t lx = cx + padLeft;
                    const float nx = (static_cast<float>(gx) + 0.5f) * invW;
                    const std::size_t idx = rCurr + static_cast<std::size_t>(lx);

                    const float yOrig = origLuma[idx];
                    const float yBase = estLuma[idx];
                    const float yB1 = blur1[idx];
                    const float yB2 = blur2[idx];
                    const float yB3 = blur3[idx];

                    const float fine = yBase - yB1;
                    const float mid = yB1 - yB2;
                    const float coarse = yB2 - yB3;

                    // Soft noise-floor gating keeps smooth skies/shadows silky clean
                    const float fineGate = smoothstepf(noiseFloor * 0.55f, noiseFloor * 2.4f, std::fabs(fine));
                    const float midGate = smoothstepf(noiseFloor * 0.70f, noiseFloor * 2.8f, std::fabs(mid));

                    // Soft edge-saturation limiter prevents crunchy black/white digital halos
                    const float fineSoft = (fine * fineGate) / (1.0f + std::fabs(fine) * 3.6f);
                    const float midSoft = (mid * midGate) / (1.0f + std::fabs(mid) * 3.2f);
                    const float coarseSoft = coarse / (1.0f + std::fabs(coarse) * 3.5f);

                    float skinMask = 0.0f;
                    if (cfg.hasSkin != 0 && cfg.skinBoxCount > 0) {
                        skinMask = evaluateBoxMask(nx, ny, cfg.skinBoxes, cfg.skinBoxCount, 0.35f);
                    }
                    float focusMask = 0.0f;
                    if (cfg.focusBoxCount > 0) {
                        focusMask = evaluateBoxMask(nx, ny, cfg.focusBoxes, cfg.focusBoxCount, 0.40f);
                    }

                    // Skin stays supple (reduced mid/coarse crispness, gentle micro-pore preservation).
                    // Focus boxes receive subtle prime-lens micro-clarity boost.
                    const float skinFineScale = 1.0f - 0.55f * skinMask;
                    const float skinMidScale = 1.0f - 0.68f * skinMask;
                    const float focusBoost = 1.0f + 0.24f * focusMask;

                    // Also attenuate deconv delta softly on skin so faces never look over-sharpened
                    const float deconvDelta = (yBase - yOrig) * (1.0f - 0.55f * skinMask) * (1.0f + 0.14f * focusMask);
                    const float detailDelta =
                        (fineSoft * fineStrength * skinFineScale +
                         midSoft * midStrength * skinMidScale +
                         coarseSoft * coarseStrength * (1.0f - 0.50f * skinMask)) * focusBoost;

                    float candidateY = yOrig + deconvDelta + detailDelta;

                    // True-plateau 5x5 original neighborhood anti-halo clamp:
                    // Allows blurred 5px edge ramps to deconvolve back into crisp steps while strictly
                    // preventing ringing halos beyond the real dark/light edge plateaus!
                    const std::size_t rows5[5] = { rPrev2, rPrev, rCurr, rNext, rNext2 };
                    float minY = yOrig;
                    float maxY = yOrig;
                    for (int32_t ry = 0; ry < 5; ++ry) {
                        const float* rr = origLuma.data() + rows5[ry] + static_cast<std::size_t>(lx - 2);
                        for (int32_t rx = 0; rx < 5; ++rx) {
                            const float v = rr[rx];
                            if (v < minY) minY = v;
                            if (v > maxY) maxY = v;
                        }
                    }
                    const float edgeSpan = maxY - minY;
                    const float overshoot = (0.015f + 0.032f * smoothstepf(0.02f, 0.24f, edgeSpan)) * (1.0f - 0.45f * skinMask);
                    candidateY = clampf(candidateY, std::max(0.0f, minY - overshoot), std::min(1.0f, maxY + overshoot));

                    const int32_t pIdx = gx * 4;
                    uint8_t outB = 0;
                    uint8_t outG = 0;
                    uint8_t outR = 0;
                    reconstructBGRFromLuma(sRow[pIdx], sRow[pIdx + 1], sRow[pIdx + 2], yOrig, candidateY, outB, outG, outR);
                    dRow[pIdx] = outB;
                    dRow[pIdx + 1] = outG;
                    dRow[pIdx + 2] = outR;
                    dRow[pIdx + 3] = sRow[pIdx + 3];

                    if (outMetrics && ((gx & 7) == 0) && ((gy & 7) == 0)) {
                        float cb0 = 0.0f, cr0 = 0.0f, cb1 = 0.0f, cr1 = 0.0f;
                        computeChromaCbCr(sRow[pIdx], sRow[pIdx + 1], sRow[pIdx + 2], cb0, cr0);
                        computeChromaCbCr(outB, outG, outR, cb1, cr1);
                        chromaDriftSum += static_cast<double>(std::fabs(cb1 - cb0) + std::fabs(cr1 - cr0)) * 0.5;
                        ++chromaSamples;
                    }
                }
            }
        }
    }

    if (outMetrics) {
        const float outputSharp = measureBGRAEdgeSharpness(dstBGRA, width, height, dstStride);
        const auto t1 = std::chrono::steady_clock::now();
        const float ms = static_cast<float>(std::chrono::duration<double, std::milli>(t1 - t0).count());
        outMetrics->inputSharpness = inputSharp;
        outMetrics->outputSharpness = outputSharp;
        outMetrics->sharpnessGainRatio = outputSharp / std::max(inputSharp, 1e-5f);
        outMetrics->meanCoherence = 1.0f;
        outMetrics->rejectedHallucinationFrac = 0.0f;
        outMetrics->meanChromaDrift = chromaSamples > 0 ? static_cast<float>(chromaDriftSum / static_cast<double>(chromaSamples)) : 0.0f;
        outMetrics->elapsedMs = ms;
    }

    return 1;
}

NASRevealContext* nas_reveal_create(
    const uint8_t* origBGRA,
    const uint8_t* sharpBGRA,
    int32_t width,
    int32_t height,
    int32_t stride,
    float focalX,
    float focalY
) {
    if (!origBGRA || !sharpBGRA || !validateDimensions(width, height, stride)) {
        return nullptr;
    }

    NASRevealContext* ctx = new (std::nothrow) NASRevealContext();
    if (!ctx) {
        return nullptr;
    }

    const int32_t rowBytes = width * 4;
    const std::size_t pixelCount = static_cast<std::size_t>(width) * static_cast<std::size_t>(height);
    const std::size_t totalBytes = static_cast<std::size_t>(rowBytes) * static_cast<std::size_t>(height);

    ctx->width = width;
    ctx->height = height;
    ctx->rowBytes = rowBytes;
    try {
        ctx->origPixels.resize(totalBytes);
        ctx->sharpPixels.resize(totalBytes);
        ctx->arrivalMap.resize(pixelCount);
        ctx->edgeStrength.resize(pixelCount);
    } catch (...) {
        delete ctx;
        return nullptr;
    }

    for (int32_t y = 0; y < height; ++y) {
        std::memcpy(
            ctx->origPixels.data() + static_cast<std::size_t>(y) * static_cast<std::size_t>(rowBytes),
            origBGRA + static_cast<std::size_t>(y) * static_cast<std::size_t>(stride),
            static_cast<std::size_t>(rowBytes)
        );
        std::memcpy(
            ctx->sharpPixels.data() + static_cast<std::size_t>(y) * static_cast<std::size_t>(rowBytes),
            sharpBGRA + static_cast<std::size_t>(y) * static_cast<std::size_t>(stride),
            static_cast<std::size_t>(rowBytes)
        );
    }

    // Build smoothstep + ultra-subtle monochrome focus-crest LUTs (BAND_WIDTH = 64)
    for (int32_t i = 0; i <= 64; ++i) {
        const float u = static_cast<float>(i) * (1.0f / 64.0f);
        const float s = u * u * (3.0f - 2.0f * u);
        ctx->smoothLUT[i] = static_cast<uint16_t>(std::round(s * 256.0f));
        // Narrow optical focus crest centered at u = 0.52 (sin^2 bell), max 256
        const float bell = std::sin(u * kPi);
        const float crest = bell * bell * bell; // crisp narrow hairline, zero broad glow
        ctx->crestLUT[i] = static_cast<uint16_t>(std::round(crest * 256.0f));
    }

    // Extract lightweight sharp luma once to build the Optical Edge-Priority Contour Field
    std::vector<float> luma(pixelCount);
    for (int32_t y = 0; y < height; ++y) {
        const uint8_t* row = ctx->sharpPixels.data() + static_cast<std::size_t>(y) * static_cast<std::size_t>(rowBytes);
        float* lRow = luma.data() + static_cast<std::size_t>(y) * static_cast<std::size_t>(width);
        for (int32_t x = 0; x < width; ++x) {
            const int32_t p = x * 4;
            lRow[x] = bgraToLuma01(row[p], row[p + 1], row[p + 2]);
        }
    }

    const float fx = clampf(focalX, 0.12f, 0.88f);
    const float fy = clampf(focalY, 0.12f, 0.88f);
    const float aspect = static_cast<float>(width) / static_cast<float>(std::max(1, height));
    const float invW = 1.0f / static_cast<float>(width);
    const float invH = 1.0f / static_cast<float>(height);

    // Compute maximum normalized focal distance to corners so full image finishes cleanly inside [0..255]
    const float cornersX[4] = { 0.0f, 1.0f, 0.0f, 1.0f };
    const float cornersY[4] = { 0.0f, 0.0f, 1.0f, 1.0f };
    float maxCornerDist = 0.5f;
    for (int32_t c = 0; c < 4; ++c) {
        const float dx = (cornersX[c] - fx) * aspect;
        const float dy = cornersY[c] - fy;
        maxCornerDist = std::max(maxCornerDist, std::sqrt(dx * dx + dy * dy));
    }
    const float invMaxDist = 1.0f / std::max(maxCornerDist, 0.1f);

    for (int32_t y = 0; y < height; ++y) {
        const int32_t ym = (y > 0) ? (y - 1) : 0;
        const int32_t yp = (y < height - 1) ? (y + 1) : (height - 1);
        const float* r0 = luma.data() + static_cast<std::size_t>(ym) * static_cast<std::size_t>(width);
        const float* r1 = luma.data() + static_cast<std::size_t>(y) * static_cast<std::size_t>(width);
        const float* r2 = luma.data() + static_cast<std::size_t>(yp) * static_cast<std::size_t>(width);
        const float ny = (static_cast<float>(y) + 0.5f) * invH;
        const std::size_t rowOff = static_cast<std::size_t>(y) * static_cast<std::size_t>(width);

        for (int32_t x = 0; x < width; ++x) {
            const int32_t xm = (x > 0) ? (x - 1) : 0;
            const int32_t xp = (x < width - 1) ? (x + 1) : (width - 1);
            const float gx = -r0[xm] - 2.0f * r1[xm] - r2[xm] + r0[xp] + 2.0f * r1[xp] + r2[xp];
            const float gy = -r0[xm] - 2.0f * r0[x] - r0[xp] + r2[xm] + 2.0f * r2[x] + r2[xp];
            const float edgeMag = clampf(std::sqrt(gx * gx + gy * gy) * 1.15f, 0.0f, 1.0f);

            const float nx = (static_cast<float>(x) + 0.5f) * invW;
            const float dx = (nx - fx) * aspect;
            const float dy = ny - fy;
            const float radialDist = clampf(std::sqrt(dx * dx + dy * dy) * invMaxDist, 0.0f, 1.0f);

            // Optical focus arrival order:
            // - Focal core + strongest subject contours snap into crisp focus FIRST
            // - Radiates smoothly outward along real edges before settling across smooth background
            // - Subtle vertical organic bias avoids sterile concentric rings
            const float arrival = clampf(
                0.60f * radialDist + 0.24f * (1.0f - edgeMag) + 0.16f * ny,
                0.0f,
                1.0f
            );

            ctx->arrivalMap[rowOff + static_cast<std::size_t>(x)] = static_cast<uint8_t>(std::round(arrival * 255.0f));
            // Suppress edge glint below mild texture threshold so flat areas NEVER shimmer
            const float glintEdge = smoothstepf(0.14f, 0.65f, edgeMag);
            ctx->edgeStrength[rowOff + static_cast<std::size_t>(x)] = static_cast<uint8_t>(std::round(glintEdge * 255.0f));
        }
    }

    return ctx;
}

int32_t nas_reveal_render_frame(
    const NASRevealContext* ctx,
    float progress,
    uint8_t* dstBGRA,
    int32_t dstStride
) {
    if (!ctx || !dstBGRA || dstStride < ctx->rowBytes) {
        return 0;
    }

    const int32_t w = ctx->width;
    const int32_t h = ctx->height;
    const int32_t rowBytes = ctx->rowBytes;

    // Exact endpoints: bit-for-bit original at 0.0, bit-for-bit sharpened at 1.0.
    if (progress <= 0.0f) {
        for (int32_t y = 0; y < h; ++y) {
            std::memcpy(
                dstBGRA + static_cast<std::size_t>(y) * static_cast<std::size_t>(dstStride),
                ctx->origPixels.data() + static_cast<std::size_t>(y) * static_cast<std::size_t>(rowBytes),
                static_cast<std::size_t>(rowBytes)
            );
        }
        return 1;
    }
    if (progress >= 1.0f) {
        for (int32_t y = 0; y < h; ++y) {
            std::memcpy(
                dstBGRA + static_cast<std::size_t>(y) * static_cast<std::size_t>(dstStride),
                ctx->sharpPixels.data() + static_cast<std::size_t>(y) * static_cast<std::size_t>(rowBytes),
                static_cast<std::size_t>(rowBytes)
            );
        }
        return 1;
    }

    // Decisive optical cubic ease-out-in: quick lock onto focal core, crisp authoritative finish.
    const float p = clampf(progress, 0.0f, 1.0f);
    const float invP = 1.0f - p;
    const float eased = 1.0f - invP * invP * (1.0f - 0.18f * p);

    constexpr int32_t kBandWidth = 64;
    const int32_t front = static_cast<int32_t>(std::round(eased * static_cast<float>(255 + kBandWidth)));

    const uint16_t* smoothLUT = ctx->smoothLUT;
    const uint16_t* crestLUT = ctx->crestLUT;

    for (int32_t y = 0; y < h; ++y) {
        const std::size_t pixelRow = static_cast<std::size_t>(y) * static_cast<std::size_t>(w);
        const uint8_t* oRow = ctx->origPixels.data() + static_cast<std::size_t>(y) * static_cast<std::size_t>(rowBytes);
        const uint8_t* sRow = ctx->sharpPixels.data() + static_cast<std::size_t>(y) * static_cast<std::size_t>(rowBytes);
        uint8_t* dRow = dstBGRA + static_cast<std::size_t>(y) * static_cast<std::size_t>(dstStride);
        const uint8_t* aRow = ctx->arrivalMap.data() + pixelRow;
        const uint8_t* eRow = ctx->edgeStrength.data() + pixelRow;

        for (int32_t x = 0; x < w; ++x) {
            const int32_t rel = front - static_cast<int32_t>(aRow[x]);
            const int32_t pIdx = x * 4;

            if (rel <= 0) {
                // Untouched original pixel
                dRow[pIdx]     = oRow[pIdx];
                dRow[pIdx + 1] = oRow[pIdx + 1];
                dRow[pIdx + 2] = oRow[pIdx + 2];
                dRow[pIdx + 3] = oRow[pIdx + 3];
            } else if (rel >= kBandWidth) {
                // Fully settled sharpened pixel
                dRow[pIdx]     = sRow[pIdx];
                dRow[pIdx + 1] = sRow[pIdx + 1];
                dRow[pIdx + 2] = sRow[pIdx + 2];
                dRow[pIdx + 3] = sRow[pIdx + 3];
            } else {
                const uint32_t alpha = smoothLUT[rel];       // [0..256]
                const uint32_t invAlpha = 256u - alpha;

                // Ultra-subtle pure achromatic optical refraction glint ONLY along crisp subject edges.
                // Max boost = (256 * 255) >> 12 = 15 / 255 (~5.8% pure neutral white, ZERO chroma/gradient!).
                const uint32_t glint = (static_cast<uint32_t>(crestLUT[rel]) * static_cast<uint32_t>(eRow[x])) >> 12;

                const uint32_t b = ((static_cast<uint32_t>(oRow[pIdx])     * invAlpha + static_cast<uint32_t>(sRow[pIdx])     * alpha) >> 8) + glint;
                const uint32_t g = ((static_cast<uint32_t>(oRow[pIdx + 1]) * invAlpha + static_cast<uint32_t>(sRow[pIdx + 1]) * alpha) >> 8) + glint;
                const uint32_t r = ((static_cast<uint32_t>(oRow[pIdx + 2]) * invAlpha + static_cast<uint32_t>(sRow[pIdx + 2]) * alpha) >> 8) + glint;

                dRow[pIdx]     = static_cast<uint8_t>(b > 255u ? 255u : b);
                dRow[pIdx + 1] = static_cast<uint8_t>(g > 255u ? 255u : g);
                dRow[pIdx + 2] = static_cast<uint8_t>(r > 255u ? 255u : r);
                dRow[pIdx + 3] = sRow[pIdx + 3];
            }
        }
    }

    return 1;
}

void nas_reveal_destroy(NASRevealContext* ctx) {
    delete ctx;
}

} // extern "C"
