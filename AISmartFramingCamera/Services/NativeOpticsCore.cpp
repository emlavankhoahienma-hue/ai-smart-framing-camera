#include "NativeOpticsCore.h"

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <vector>

#if defined(__ARM_NEON) || defined(__aarch64__)
#include <arm_neon.h>
#define NOC_HAS_NEON 1
#else
#define NOC_HAS_NEON 0
#endif

namespace {

constexpr float kPi = 3.14159265358979323846f;

inline float clampf(float v, float lo, float hi) noexcept {
    return v < lo ? lo : (v > hi ? hi : v);
}

inline int32_t clampi(int32_t v, int32_t lo, int32_t hi) noexcept {
    return v < lo ? lo : (v > hi ? hi : v);
}

inline uint8_t floatToU8(float v) noexcept {
    const float c = clampf(v + 0.5f, 0.0f, 255.0f);
    return static_cast<uint8_t>(c);
}

// Compute the isotropic hyperbolic rectilinear parameter k in [0.0, 0.88]
// from zoomFactor in [0.5, 1.0] and scene architectural rigidity in [0.0, 1.0].
// Using phi_k(t) = tanh(k * t) / tanh(k):
//   - phi_k(0) = 0, phi_k(+-1) = +-1 (exact full-frame bounds, zero corner clipping)
//   - phi_k'(0) = k / tanh(k) > 1 (genuine wide pullback in center)
//   - Same k on X and Y => exact 1:1 aspect ratio at center (no face distortion)
//   - Separable in u and v => 100% straight vertical AND horizontal lines (zero fisheye curve!)
inline float resolveRectilinearK(float zoomFactor, float architecturalRigidity) noexcept {
    const float progress = clampf((1.0f - zoomFactor) / 0.5f, 0.0f, 1.0f);
    if (progress <= 1e-4f) {
        return 0.0f;
    }
    const float rigidity = clampf(architecturalRigidity, 0.0f, 1.0f);
    // Slightly gentler compression when strong architectural lines sit near edges
    const float maxK = 0.86f - 0.14f * rigidity;
    return maxK * progress;
}

inline float evalRectilinearMap1D(float t, float k, float invTanhK) noexcept {
    if (k <= 1e-4f) {
        return t;
    }
    return std::tanh(k * t) * invTanhK;
}

inline float evalRectilinearDeriv1D(float t, float k, float invTanhK) noexcept {
    if (k <= 1e-4f) {
        return 1.0f;
    }
    const float th = std::tanh(k * t);
    const float sech2 = 1.0f - th * th;
    return k * sech2 * invTanhK;
}

// Windowed Lanczos-3 kernel: sinc(x) * sinc(x / 3) for |x| < 3
inline float lanczos3Weight(float x) noexcept {
    const float ax = std::fabs(x);
    if (ax < 1e-6f) {
        return 1.0f;
    }
    if (ax >= 3.0f) {
        return 0.0f;
    }
    const float px = kPi * ax;
    const float px3 = px / 3.0f;
    return (std::sin(px) / px) * (std::sin(px3) / px3);
}

inline void buildLanczos3Taps(float frac, float outWeights[6]) noexcept {
    float sum = 0.0f;
    for (int i = 0; i < 6; ++i) {
        const float dist = static_cast<float>(i - 2) - frac;
        const float w = lanczos3Weight(dist);
        outWeights[i] = w;
        sum += w;
    }
    if (std::fabs(sum) > 1e-6f) {
        const float invSum = 1.0f / sum;
        for (int i = 0; i < 6; ++i) {
            outWeights[i] *= invSum;
        }
    }
}

// Small 3x3 symmetric linear solver (Gaussian elimination with partial pivoting)
bool solve3x3(double A[3][3], double b[3], double x[3]) noexcept {
    double M[3][4];
    for (int r = 0; r < 3; ++r) {
        for (int c = 0; c < 3; ++c) {
            M[r][c] = A[r][c];
        }
        M[r][3] = b[r];
    }

    for (int col = 0; col < 3; ++col) {
        int pivotRow = col;
        double maxAbs = std::fabs(M[col][col]);
        for (int r = col + 1; r < 3; ++r) {
            const double val = std::fabs(M[r][col]);
            if (val > maxAbs) {
                maxAbs = val;
                pivotRow = r;
            }
        }
        if (maxAbs < 1e-9) {
            return false;
        }
        if (pivotRow != col) {
            for (int c = col; c < 4; ++c) {
                std::swap(M[col][c], M[pivotRow][c]);
            }
        }
        const double diag = M[col][col];
        for (int r = col + 1; r < 3; ++r) {
            const double factor = M[r][col] / diag;
            for (int c = col; c < 4; ++c) {
                M[r][c] -= factor * M[col][c];
            }
        }
    }

    for (int r = 2; r >= 0; --r) {
        double sum = M[r][3];
        for (int c = r + 1; c < 3; ++c) {
            sum -= M[r][c] * x[c];
        }
        if (std::fabs(M[r][r]) < 1e-9) {
            return false;
        }
        x[r] = sum / M[r][r];
    }
    return true;
}

inline float medianOfSmall(float* values, int32_t count) noexcept {
    if (count <= 0) {
        return 0.0f;
    }
    std::sort(values, values + count);
    if ((count & 1) != 0) {
        return values[count / 2];
    }
    return 0.5f * (values[count / 2 - 1] + values[count / 2]);
}

} // namespace

// ============================================================================
// 1. 0.5x Rectilinear-Conformal Ultra-Wide Optical Engine Implementation
// ============================================================================

NOCUltraWideSceneMetrics noc_uw_analyze_scene_bgra(
    const uint8_t* srcBase,
    int32_t width,
    int32_t height,
    int32_t rowBytes
) {
    NOCUltraWideSceneMetrics out{0.35f, 0.35f, 0.80f};
    if (!srcBase || width < 16 || height < 16 || rowBytes < width * 4) {
        return out;
    }

    const int32_t stepX = std::max<int32_t>(1, width / 64);
    const int32_t stepY = std::max<int32_t>(1, height / 48);

    double axisAlignedEdgeEnergy = 0.0;
    double totalEdgeEnergy = 0.0;
    double peripheralEdgeSum = 0.0;
    double peripheralCount = 0.0;

    for (int32_t y = stepY; y < height - stepY; y += stepY) {
        const float ny = (static_cast<float>(y) / static_cast<float>(height) - 0.5f) * 2.0f;
        const bool isOuterY = std::fabs(ny) > 0.62f;

        const uint8_t* rowUp = srcBase + static_cast<size_t>(y - stepY) * static_cast<size_t>(rowBytes);
        const uint8_t* rowMid = srcBase + static_cast<size_t>(y) * static_cast<size_t>(rowBytes);
        const uint8_t* rowDn = srcBase + static_cast<size_t>(y + stepY) * static_cast<size_t>(rowBytes);

        for (int32_t x = stepX; x < width - stepX; x += stepX) {
            const float nx = (static_cast<float>(x) / static_cast<float>(width) - 0.5f) * 2.0f;
            const bool isOuter = isOuterY || (std::fabs(nx) > 0.62f);

            const int32_t oL = (x - stepX) * 4 + 1; // Green channel ~71.5% Rec.709 luma
            const int32_t oC = x * 4 + 1;
            const int32_t oR = (x + stepX) * 4 + 1;

            const float gx = static_cast<float>(rowMid[oR]) - static_cast<float>(rowMid[oL]);
            const float gy = static_cast<float>(rowDn[oC]) - static_cast<float>(rowUp[oC]);
            const float ax = std::fabs(gx);
            const float ay = std::fabs(gy);
            const float mag = std::sqrt(gx * gx + gy * gy);

            if (mag > 12.0f) {
                totalEdgeEnergy += static_cast<double>(mag);
                // Strong horizontal or vertical structural edges (walls, horizons, buildings)
                const float ratio = (ax > ay) ? (ay / (ax + 1e-4f)) : (ax / (ay + 1e-4f));
                if (ratio < 0.24f) {
                    axisAlignedEdgeEnergy += static_cast<double>(mag);
                }
            }
            if (isOuter) {
                peripheralEdgeSum += static_cast<double>(mag);
                peripheralCount += 1.0;
            }
        }
    }

    const float archStrength = (totalEdgeEnergy > 1e-3)
        ? clampf(static_cast<float>(axisAlignedEdgeEnergy / totalEdgeEnergy), 0.0f, 1.0f)
        : 0.35f;
    const float periphDensity = (peripheralCount > 1.0)
        ? clampf(static_cast<float>((peripheralEdgeSum / peripheralCount) / 36.0), 0.0f, 1.0f)
        : 0.35f;

    out.architecturalLineStrength = archStrength;
    out.peripheralDetailDensity = periphDensity;
    out.recommendedK = resolveRectilinearK(0.5f, archStrength);
    return out;
}

void noc_uw_build_rectilinear_mesh(
    float zoomFactor,
    float imageAspect,
    float architecturalRigidity,
    int32_t meshW,
    int32_t meshH,
    float* outMeshRGBA32F
) {
    (void)imageAspect;
    if (!outMeshRGBA32F || meshW < 2 || meshH < 2) {
        return;
    }

    const float k = resolveRectilinearK(zoomFactor, architecturalRigidity);
    const float progress = clampf((1.0f - zoomFactor) / 0.5f, 0.0f, 1.0f);
    const float invTanhK = (k > 1e-4f) ? (1.0f / std::tanh(k)) : 1.0f;

    const float invWm1 = 1.0f / static_cast<float>(meshW - 1);
    const float invHm1 = 1.0f / static_cast<float>(meshH - 1);

    std::vector<float> uMap(static_cast<size_t>(meshW));
    std::vector<float> uDeriv(static_cast<size_t>(meshW));
    for (int32_t ix = 0; ix < meshW; ++ix) {
        const float u = static_cast<float>(ix) * invWm1 * 2.0f - 1.0f;
        uMap[static_cast<size_t>(ix)] = evalRectilinearMap1D(u, k, invTanhK);
        uDeriv[static_cast<size_t>(ix)] = evalRectilinearDeriv1D(u, k, invTanhK);
    }

    for (int32_t iy = 0; iy < meshH; ++iy) {
        const float v = static_cast<float>(iy) * invHm1 * 2.0f - 1.0f;
        const float vSrcNorm = evalRectilinearMap1D(v, k, invTanhK);
        const float vDeriv = evalRectilinearDeriv1D(v, k, invTanhK);
        const float srcV = clampf(vSrcNorm * 0.5f + 0.5f, 0.0f, 1.0f);
        const float v2 = v * v;

        for (int32_t ix = 0; ix < meshW; ++ix) {
            const float u = static_cast<float>(ix) * invWm1 * 2.0f - 1.0f;
            const float uSrcNorm = uMap[static_cast<size_t>(ix)];
            const float srcU = clampf(uSrcNorm * 0.5f + 0.5f, 0.0f, 1.0f);

            // Exact local scale Jacobian: < 1 near borders where pixels expand -> restore micro-clarity
            const float localScale = std::sqrt(std::max(1e-4f, uDeriv[static_cast<size_t>(ix)] * vDeriv));
            const float expansionExcess = std::max(0.0f, (1.0f / localScale) - 1.0f);
            const float sharpenBoost = clampf(expansionExcess * 1.55f + 0.14f * progress, 0.0f, 0.90f);

            // Subtle natural 13mm optical cos^4 micro-vignette (max 5.5% in extreme corners)
            const float r2 = std::min(2.0f, u * u + v2);
            const float vignette = 1.0f - (0.028f * progress * r2);

            const size_t idx = (static_cast<size_t>(iy) * static_cast<size_t>(meshW) + static_cast<size_t>(ix)) * 4;
            outMeshRGBA32F[idx + 0] = srcU;
            outMeshRGBA32F[idx + 1] = srcV;
            outMeshRGBA32F[idx + 2] = sharpenBoost;
            outMeshRGBA32F[idx + 3] = vignette;
        }
    }
}

void noc_uw_render_lanczos3_rgba8_rows(
    const uint8_t* srcRGBA,
    int32_t srcWidth,
    int32_t srcHeight,
    int32_t srcRowBytes,
    uint8_t* dstRGBA,
    int32_t dstWidth,
    int32_t dstHeight,
    int32_t dstRowBytes,
    float zoomFactor,
    float architecturalRigidity,
    NOCHorizonTransformParams horizon,
    int32_t rowStart,
    int32_t rowEnd
) {
    if (!srcRGBA || !dstRGBA || srcWidth < 4 || srcHeight < 4 || dstWidth < 4 || dstHeight < 4) {
        return;
    }

    const int32_t y0 = clampi(rowStart, 0, dstHeight);
    const int32_t y1 = clampi(rowEnd, y0, dstHeight);
    if (y0 >= y1) {
        return;
    }

    const float k = resolveRectilinearK(zoomFactor, architecturalRigidity);
    const float progress = clampf((1.0f - zoomFactor) / 0.5f, 0.0f, 1.0f);
    const float invTanhK = (k > 1e-4f) ? (1.0f / std::tanh(k)) : 1.0f;

    const bool hasHorizon = (std::fabs(horizon.rollRadians) > 0.0005f) ||
                            (horizon.zoomScale > 1.001f) ||
                            (std::fabs(horizon.shakeNormX) > 1e-5f) ||
                            (std::fabs(horizon.shakeNormY) > 1e-5f);
    const float cosR = hasHorizon ? std::cos(horizon.rollRadians) : 1.0f;
    const float sinR = hasHorizon ? std::sin(horizon.rollRadians) : 0.0f;
    const float invHZoom = hasHorizon ? (1.0f / std::max(1.0f, horizon.zoomScale)) : 1.0f;

    const float srcMaxX = static_cast<float>(srcWidth - 1);
    const float srcMaxY = static_cast<float>(srcHeight - 1);
    const float invDstW = 1.0f / static_cast<float>(dstWidth);
    const float invDstH = 1.0f / static_cast<float>(dstHeight);

    // Precompute X mapping when no horizon rotation is active for extreme speed
    std::vector<float> mappedX;
    std::vector<float> uSq;
    if (!hasHorizon) {
        mappedX.resize(static_cast<size_t>(dstWidth));
        uSq.resize(static_cast<size_t>(dstWidth));
        for (int32_t x = 0; x < dstWidth; ++x) {
            const float u = ((static_cast<float>(x) + 0.5f) * invDstW - 0.5f) * 2.0f;
            const float uSrc = evalRectilinearMap1D(u, k, invTanhK);
            mappedX[static_cast<size_t>(x)] = clampf((uSrc * 0.5f + 0.5f) * static_cast<float>(srcWidth) - 0.5f, 0.0f, srcMaxX);
            uSq[static_cast<size_t>(x)] = u * u;
        }
    }

    for (int32_t y = y0; y < y1; ++y) {
        const float v = ((static_cast<float>(y) + 0.5f) * invDstH - 0.5f) * 2.0f;
        const float vSrc = evalRectilinearMap1D(v, k, invTanhK);
        const float v2 = v * v;
        uint8_t* dstRow = dstRGBA + static_cast<size_t>(y) * static_cast<size_t>(dstRowBytes);

        for (int32_t x = 0; x < dstWidth; ++x) {
            float sx;
            float sy;
            float r2;

            if (!hasHorizon) {
                sx = mappedX[static_cast<size_t>(x)];
                sy = clampf((vSrc * 0.5f + 0.5f) * static_cast<float>(srcHeight) - 0.5f, 0.0f, srcMaxY);
                r2 = std::min(2.0f, uSq[static_cast<size_t>(x)] + v2);
            } else {
                const float u = ((static_cast<float>(x) + 0.5f) * invDstW - 0.5f) * 2.0f;
                const float uSrc = evalRectilinearMap1D(u, k, invTanhK);
                // Apply inverse horizon transform around image center
                const float px = (uSrc * 0.5f - horizon.shakeNormX) * static_cast<float>(srcWidth);
                const float py = (vSrc * 0.5f - horizon.shakeNormY) * static_cast<float>(srcHeight);
                const float rx = (px * cosR + py * sinR) * invHZoom + 0.5f * static_cast<float>(srcWidth) - 0.5f;
                const float ry = (-px * sinR + py * cosR) * invHZoom + 0.5f * static_cast<float>(srcHeight) - 0.5f;
                sx = clampf(rx, 0.0f, srcMaxX);
                sy = clampf(ry, 0.0f, srcMaxY);
                r2 = std::min(2.0f, u * u + v2);
            }

            const int32_t bx = static_cast<int32_t>(std::floor(sx));
            const int32_t by = static_cast<int32_t>(std::floor(sy));
            const float fx = sx - static_cast<float>(bx);
            const float fy = sy - static_cast<float>(by);

            float wx[6];
            float wy[6];
            buildLanczos3Taps(fx, wx);
            buildLanczos3Taps(fy, wy);

            float accR = 0.0f;
            float accG = 0.0f;
            float accB = 0.0f;
            float minR = 255.0f, minG = 255.0f, minB = 255.0f;
            float maxR = 0.0f, maxG = 0.0f, maxB = 0.0f;

#if NOC_HAS_NEON
            float32x4_t accVec = vdupq_n_f32(0.0f);
            float32x4_t minVec = vdupq_n_f32(255.0f);
            float32x4_t maxVec = vdupq_n_f32(0.0f);
#endif

            for (int32_t j = 0; j < 6; ++j) {
                const int32_t syIdx = clampi(by + j - 2, 0, srcHeight - 1);
                const uint8_t* sRow = srcRGBA + static_cast<size_t>(syIdx) * static_cast<size_t>(srcRowBytes);
                const float wj = wy[j];

#if NOC_HAS_NEON
                float32x4_t rowVec = vdupq_n_f32(0.0f);
                for (int32_t i = 0; i < 6; ++i) {
                    const int32_t sxIdx = clampi(bx + i - 2, 0, srcWidth - 1);
                    const uint8_t* p = sRow + static_cast<size_t>(sxIdx) * 4;
                    const float vals[4] = {
                        static_cast<float>(p[0]),
                        static_cast<float>(p[1]),
                        static_cast<float>(p[2]),
                        255.0f
                    };
                    const float32x4_t pv = vld1q_f32(vals);
                    rowVec = vmlaq_n_f32(rowVec, pv, wx[i]);
                    if ((j == 2 || j == 3) && (i == 2 || i == 3)) {
                        minVec = vminq_f32(minVec, pv);
                        maxVec = vmaxq_f32(maxVec, pv);
                    }
                }
                accVec = vmlaq_n_f32(accVec, rowVec, wj);
#else
                float rowR = 0.0f, rowG = 0.0f, rowB = 0.0f;
                for (int32_t i = 0; i < 6; ++i) {
                    const int32_t sxIdx = clampi(bx + i - 2, 0, srcWidth - 1);
                    const uint8_t* p = sRow + static_cast<size_t>(sxIdx) * 4;
                    const float pr = static_cast<float>(p[0]);
                    const float pg = static_cast<float>(p[1]);
                    const float pb = static_cast<float>(p[2]);
                    const float wi = wx[i];
                    rowR += pr * wi;
                    rowG += pg * wi;
                    rowB += pb * wi;
                    if ((j == 2 || j == 3) && (i == 2 || i == 3)) {
                        minR = std::min(minR, pr); maxR = std::max(maxR, pr);
                        minG = std::min(minG, pg); maxG = std::max(maxG, pg);
                        minB = std::min(minB, pb); maxB = std::max(maxB, pb);
                    }
                }
                accR += rowR * wj;
                accG += rowG * wj;
                accB += rowB * wj;
#endif
            }

#if NOC_HAS_NEON
            float tmpAcc[4], tmpMin[4], tmpMax[4];
            vst1q_f32(tmpAcc, accVec);
            vst1q_f32(tmpMin, minVec);
            vst1q_f32(tmpMax, maxVec);
            accR = tmpAcc[0]; accG = tmpAcc[1]; accB = tmpAcc[2];
            minR = tmpMin[0]; minG = tmpMin[1]; minB = tmpMin[2];
            maxR = tmpMax[0]; maxG = tmpMax[1]; maxB = tmpMax[2];
#endif

            // Anti-ringing clamp with tiny 4% overshoot allowance to keep crisp Lanczos edges without dark halos
            const float padR = (maxR - minR) * 0.04f;
            const float padG = (maxG - minG) * 0.04f;
            const float padB = (maxB - minB) * 0.04f;
            const float vignette = 1.0f - (0.025f * progress * r2);

            const float outR = clampf(accR, minR - padR, maxR + padR) * vignette;
            const float outG = clampf(accG, minG - padG, maxG + padG) * vignette;
            const float outB = clampf(accB, minB - padB, maxB + padB) * vignette;

            uint8_t* dp = dstRow + static_cast<size_t>(x) * 4;
            dp[0] = floatToU8(outR);
            dp[1] = floatToU8(outG);
            dp[2] = floatToU8(outB);
            dp[3] = 255;
        }
    }
}

void noc_uw_restore_edge_clarity_rgba8_rows(
    const uint8_t* srcRGBA,
    int32_t width,
    int32_t height,
    int32_t srcRowBytes,
    uint8_t* dstRGBA,
    int32_t dstRowBytes,
    float zoomFactor,
    float architecturalRigidity,
    int32_t rowStart,
    int32_t rowEnd
) {
    if (!srcRGBA || !dstRGBA || width < 4 || height < 4) {
        return;
    }

    const int32_t y0 = clampi(rowStart, 0, height);
    const int32_t y1 = clampi(rowEnd, y0, height);
    if (y0 >= y1) {
        return;
    }

    const float k = resolveRectilinearK(zoomFactor, architecturalRigidity);
    const float progress = clampf((1.0f - zoomFactor) / 0.5f, 0.0f, 1.0f);
    const float invTanhK = (k > 1e-4f) ? (1.0f / std::tanh(k)) : 1.0f;
    const float invW = 1.0f / static_cast<float>(width);
    const float invH = 1.0f / static_cast<float>(height);

    std::vector<float> uDeriv(static_cast<size_t>(width));
    for (int32_t x = 0; x < width; ++x) {
        const float u = ((static_cast<float>(x) + 0.5f) * invW - 0.5f) * 2.0f;
        uDeriv[static_cast<size_t>(x)] = evalRectilinearDeriv1D(u, k, invTanhK);
    }

    for (int32_t y = y0; y < y1; ++y) {
        const float v = ((static_cast<float>(y) + 0.5f) * invH - 0.5f) * 2.0f;
        const float vDeriv = evalRectilinearDeriv1D(v, k, invTanhK);

        const int32_t yUp = clampi(y - 1, 0, height - 1);
        const int32_t yDn = clampi(y + 1, 0, height - 1);
        const uint8_t* rUp = srcRGBA + static_cast<size_t>(yUp) * static_cast<size_t>(srcRowBytes);
        const uint8_t* rMid = srcRGBA + static_cast<size_t>(y) * static_cast<size_t>(srcRowBytes);
        const uint8_t* rDn = srcRGBA + static_cast<size_t>(yDn) * static_cast<size_t>(srcRowBytes);
        uint8_t* dRow = dstRGBA + static_cast<size_t>(y) * static_cast<size_t>(dstRowBytes);

        for (int32_t x = 0; x < width; ++x) {
            const int32_t xL = clampi(x - 1, 0, width - 1);
            const int32_t xR = clampi(x + 1, 0, width - 1);

            const uint8_t* pC = rMid + static_cast<size_t>(x) * 4;
            const uint8_t* pL = rMid + static_cast<size_t>(xL) * 4;
            const uint8_t* pR = rMid + static_cast<size_t>(xR) * 4;
            const uint8_t* pU = rUp + static_cast<size_t>(x) * 4;
            const uint8_t* pD = rDn + static_cast<size_t>(x) * 4;

            const float localScale = std::sqrt(std::max(1e-4f, uDeriv[static_cast<size_t>(x)] * vDeriv));
            const float stretchExcess = std::max(0.0f, (1.0f / localScale) - 1.0f);
            // Adaptive edge restoration: stronger in expanded periphery, gentle in crisp center
            const float gain = clampf(0.18f * progress + stretchExcess * 1.15f, 0.0f, 0.72f);

            const float cR = static_cast<float>(pC[0]);
            const float cG = static_cast<float>(pC[1]);
            const float cB = static_cast<float>(pC[2]);

            const float avgR = 0.25f * (static_cast<float>(pL[0]) + static_cast<float>(pR[0]) + static_cast<float>(pU[0]) + static_cast<float>(pD[0]));
            const float avgG = 0.25f * (static_cast<float>(pL[1]) + static_cast<float>(pR[1]) + static_cast<float>(pU[1]) + static_cast<float>(pD[1]));
            const float avgB = 0.25f * (static_cast<float>(pL[2]) + static_cast<float>(pR[2]) + static_cast<float>(pU[2]) + static_cast<float>(pD[2]));

            // Luma-driven halo-clamped unsharp (avoids amplifying chroma noise)
            const float lumaC = 0.2126f * cR + 0.7152f * cG + 0.0722f * cB;
            const float lumaAvg = 0.2126f * avgR + 0.7152f * avgG + 0.0722f * avgB;
            float detail = lumaC - lumaAvg;
            // Suppress micro noise floor (< 1.5 luma levels) and clamp extreme halo spikes
            if (std::fabs(detail) < 1.5f) {
                detail = 0.0f;
            }
            const float delta = clampf(detail * gain, -24.0f, 24.0f);

            uint8_t* dp = dRow + static_cast<size_t>(x) * 4;
            dp[0] = floatToU8(cR + delta);
            dp[1] = floatToU8(cG + delta);
            dp[2] = floatToU8(cB + delta);
            dp[3] = 255;
        }
    }
}

// ============================================================================
// 2. Ultra Sharp Multi-Frame Super-Resolution C++20 NEON Core Implementation
// ============================================================================

float noc_us_evaluate_sharpness_bgra(
    const uint8_t* srcBase,
    int32_t width,
    int32_t height,
    int32_t rowBytes
) {
    if (!srcBase || width < 16 || height < 16 || rowBytes < width * 4) {
        return 0.0f;
    }

    const int32_t step = (width >= 2000) ? 4 : 2;
    double weightedTenengrad = 0.0;
    double sumLap = 0.0;
    double sumLapSq = 0.0;
    double weightSum = 0.0;
    double lapCount = 0.0;

    for (int32_t y = step; y < height - step; y += step) {
        const float ny = (static_cast<float>(y) / static_cast<float>(height)) - 0.5f;
        const bool inCenterY = std::fabs(ny) <= 0.35f;

        const uint8_t* rU = srcBase + static_cast<size_t>(y - 1) * static_cast<size_t>(rowBytes);
        const uint8_t* rM = srcBase + static_cast<size_t>(y) * static_cast<size_t>(rowBytes);
        const uint8_t* rD = srcBase + static_cast<size_t>(y + 1) * static_cast<size_t>(rowBytes);

        for (int32_t x = step; x < width - step; x += step) {
            const float nx = (static_cast<float>(x) / static_cast<float>(width)) - 0.5f;
            const double w = (inCenterY && std::fabs(nx) <= 0.35f) ? 2.2 : 1.0;

            const int32_t oL = (x - 1) * 4 + 1;
            const int32_t oC = x * 4 + 1;
            const int32_t oR = (x + 1) * 4 + 1;

            const double c = static_cast<double>(rM[oC]);
            // Skip saturated clipped highlight/shadow regions
            if (c <= 3.0 || c >= 252.0) {
                continue;
            }
            const double ul = static_cast<double>(rU[oL]);
            const double uc = static_cast<double>(rU[oC]);
            const double ur = static_cast<double>(rU[oR]);
            const double ml = static_cast<double>(rM[oL]);
            const double mr = static_cast<double>(rM[oR]);
            const double dl = static_cast<double>(rD[oL]);
            const double dc = static_cast<double>(rD[oC]);
            const double dr = static_cast<double>(rD[oR]);

            // Sobel Tenengrad gradient energy
            const double gx = -ul + ur - 2.0 * ml + 2.0 * mr - dl + dr;
            const double gy = -ul - 2.0 * uc - ur + dl + 2.0 * dc + dr;
            weightedTenengrad += w * (gx * gx + gy * gy) * 0.0625;
            weightSum += w;

            // Discrete Laplacian variance
            const double lap = 4.0 * c - ml - mr - uc - dc;
            sumLap += lap;
            sumLapSq += lap * lap;
            lapCount += 1.0;
        }
    }

    if (weightSum < 10.0 || lapCount < 10.0) {
        return 0.0f;
    }
    const double meanLap = sumLap / lapCount;
    const double lapVar = std::max(0.0, (sumLapSq / lapCount) - (meanLap * meanLap));
    const double tenengrad = weightedTenengrad / weightSum;
    return static_cast<float>(0.65 * tenengrad + 0.35 * lapVar);
}

float noc_us_evaluate_sharpness_luma(
    const uint8_t* lumaBase,
    int32_t width,
    int32_t height,
    int32_t rowBytes
) {
    if (!lumaBase || width < 16 || height < 16 || rowBytes < width) {
        return 0.0f;
    }

    const int32_t step = (width >= 2000) ? 4 : 2;
    double weightedTenengrad = 0.0;
    double sumLap = 0.0;
    double sumLapSq = 0.0;
    double weightSum = 0.0;
    double lapCount = 0.0;

    for (int32_t y = step; y < height - step; y += step) {
        const float ny = (static_cast<float>(y) / static_cast<float>(height)) - 0.5f;
        const bool inCenterY = std::fabs(ny) <= 0.35f;

        const uint8_t* rU = lumaBase + static_cast<size_t>(y - 1) * static_cast<size_t>(rowBytes);
        const uint8_t* rM = lumaBase + static_cast<size_t>(y) * static_cast<size_t>(rowBytes);
        const uint8_t* rD = lumaBase + static_cast<size_t>(y + 1) * static_cast<size_t>(rowBytes);

        for (int32_t x = step; x < width - step; x += step) {
            const float nx = (static_cast<float>(x) / static_cast<float>(width)) - 0.5f;
            const double w = (inCenterY && std::fabs(nx) <= 0.35f) ? 2.2 : 1.0;

            const double c = static_cast<double>(rM[x]);
            if (c <= 3.0 || c >= 252.0) {
                continue;
            }
            const double ul = static_cast<double>(rU[x - 1]);
            const double uc = static_cast<double>(rU[x]);
            const double ur = static_cast<double>(rU[x + 1]);
            const double ml = static_cast<double>(rM[x - 1]);
            const double mr = static_cast<double>(rM[x + 1]);
            const double dl = static_cast<double>(rD[x - 1]);
            const double dc = static_cast<double>(rD[x]);
            const double dr = static_cast<double>(rD[x + 1]);

            const double gx = -ul + ur - 2.0 * ml + 2.0 * mr - dl + dr;
            const double gy = -ul - 2.0 * uc - ur + dl + 2.0 * dc + dr;
            weightedTenengrad += w * (gx * gx + gy * gy) * 0.0625;
            weightSum += w;

            const double lap = 4.0 * c - ml - mr - uc - dc;
            sumLap += lap;
            sumLapSq += lap * lap;
            lapCount += 1.0;
        }
    }

    if (weightSum < 10.0 || lapCount < 10.0) {
        return 0.0f;
    }
    const double meanLap = sumLap / lapCount;
    const double lapVar = std::max(0.0, (sumLapSq / lapCount) - (meanLap * meanLap));
    const double tenengrad = weightedTenengrad / weightSum;
    return static_cast<float>(0.65 * tenengrad + 0.35 * lapVar);
}

NOCMotionFieldStats noc_us_regularize_motion_field(
    NOCTileMotionVector* tileVectors,
    int32_t numTilesX,
    int32_t numTilesY
) {
    NOCMotionFieldStats stats{0.0f, 1.0f, 0.0f, 0.0f, false};
    if (!tileVectors || numTilesX <= 0 || numTilesY <= 0) {
        return stats;
    }

    const int32_t totalTiles = numTilesX * numTilesY;
    std::vector<NOCTileMotionVector> snapshot(tileVectors, tileVectors + totalTiles);

    const double cx = 0.5 * static_cast<double>(numTilesX - 1);
    const double cy = 0.5 * static_cast<double>(numTilesY - 1);
    const double invSpanX = 1.0 / std::max(1.0, static_cast<double>(numTilesX));
    const double invSpanY = 1.0 / std::max(1.0, static_cast<double>(numTilesY));

    // Step 1: Fit global 2D affine camera shake model using 4 iterations of Huber-IRLS:
    //   dx(tx, ty) = px[0] + px[1] * u + px[2] * v
    //   dy(tx, ty) = py[0] + py[1] * u + py[2] * v
    double px[3] = {0.0, 0.0, 0.0};
    double py[3] = {0.0, 0.0, 0.0};

    int32_t initialValid = 0;
    double sadSum = 0.0;
    for (int32_t i = 0; i < totalTiles; ++i) {
        const auto& mv = snapshot[static_cast<size_t>(i)];
        if (mv.isInvalid == 0 && std::isfinite(mv.dx) && std::isfinite(mv.dy) &&
            std::fabs(mv.dx) <= 64.0f && std::fabs(mv.dy) <= 64.0f) {
            initialValid += 1;
            sadSum += static_cast<double>(mv.sadError);
        }
    }

    if (initialValid < std::max<int32_t>(4, totalTiles / 20)) {
        stats.validTileRatio = static_cast<float>(initialValid) / static_cast<float>(std::max<int32_t>(1, totalTiles));
        stats.meanAlignmentError = 1.0f;
        stats.isReliable = false;
        return stats;
    }

    bool modelValid = false;
    const double huberDelta = 1.25;
    for (int iter = 0; iter < 4; ++iter) {
        double A[3][3] = {{1e-4, 0.0, 0.0}, {0.0, 1e-4, 0.0}, {0.0, 0.0, 1e-4}};
        double bx[3] = {0.0, 0.0, 0.0};
        double by[3] = {0.0, 0.0, 0.0};

        for (int32_t ty = 0; ty < numTilesY; ++ty) {
            const double v = (static_cast<double>(ty) - cy) * invSpanY;
            for (int32_t tx = 0; tx < numTilesX; ++tx) {
                const auto& mv = snapshot[static_cast<size_t>(ty * numTilesX + tx)];
                if (mv.isInvalid != 0 || !std::isfinite(mv.dx) || !std::isfinite(mv.dy)) {
                    continue;
                }
                const double u = (static_cast<double>(tx) - cx) * invSpanX;
                double w = 1.0 / (0.02 + static_cast<double>(std::max(0.0f, mv.sadError)));
                if (iter > 0) {
                    const double predX = px[0] + px[1] * u + px[2] * v;
                    const double predY = py[0] + py[1] * u + py[2] * v;
                    const double err = std::hypot(static_cast<double>(mv.dx) - predX, static_cast<double>(mv.dy) - predY);
                    if (err > huberDelta) {
                        w *= (huberDelta / err);
                    }
                }
                const double basis[3] = {1.0, u, v};
                for (int r = 0; r < 3; ++r) {
                    bx[r] += w * basis[r] * static_cast<double>(mv.dx);
                    by[r] += w * basis[r] * static_cast<double>(mv.dy);
                    for (int c = 0; c < 3; ++c) {
                        A[r][c] += w * basis[r] * basis[c];
                    }
                }
            }
        }

        double nextPx[3] = {0.0, 0.0, 0.0};
        double nextPy[3] = {0.0, 0.0, 0.0};
        if (solve3x3(A, bx, nextPx) && solve3x3(A, by, nextPy)) {
            for (int i = 0; i < 3; ++i) {
                px[i] = nextPx[i];
                py[i] = nextPy[i];
            }
            modelValid = true;
        } else {
            break;
        }
    }

    // Step 2: Repair invalid & outlier tiles using 3x3 spatial median + global consensus model
    int32_t inlierCount = 0;
    double inlierSadSum = 0.0;

    for (int32_t ty = 0; ty < numTilesY; ++ty) {
        const double v = (static_cast<double>(ty) - cy) * invSpanY;
        for (int32_t tx = 0; tx < numTilesX; ++tx) {
            const int32_t idx = ty * numTilesX + tx;
            const auto& mv = snapshot[static_cast<size_t>(idx)];
            const double u = (static_cast<double>(tx) - cx) * invSpanX;
            const float modelDx = modelValid ? static_cast<float>(px[0] + px[1] * u + px[2] * v) : 0.0f;
            const float modelDy = modelValid ? static_cast<float>(py[0] + py[1] * u + py[2] * v) : 0.0f;

            // Gather 3x3 valid neighbor vectors
            float nbX[9];
            float nbY[9];
            int32_t nbCount = 0;
            for (int32_t dy = -1; dy <= 1; ++dy) {
                const int32_t ny = ty + dy;
                if (ny < 0 || ny >= numTilesY) continue;
                for (int32_t dx = -1; dx <= 1; ++dx) {
                    const int32_t nx = tx + dx;
                    if (nx < 0 || nx >= numTilesX) continue;
                    const auto& nMv = snapshot[static_cast<size_t>(ny * numTilesX + nx)];
                    if (nMv.isInvalid == 0 && std::isfinite(nMv.dx) && std::isfinite(nMv.dy)) {
                        nbX[nbCount] = nMv.dx;
                        nbY[nbCount] = nMv.dy;
                        nbCount += 1;
                    }
                }
            }

            const float medX = (nbCount >= 3) ? medianOfSmall(nbX, nbCount) : modelDx;
            const float medY = (nbCount >= 3) ? medianOfSmall(nbY, nbCount) : modelDy;

            const bool finite = std::isfinite(mv.dx) && std::isfinite(mv.dy);
            const float modelDev = finite ? std::hypot(mv.dx - modelDx, mv.dy - modelDy) : 999.0f;
            const float medDev = finite ? std::hypot(mv.dx - medX, mv.dy - medY) : 999.0f;

            const bool isOutlier = (mv.isInvalid != 0) || !finite ||
                                   (modelValid && modelDev > 3.25f && medDev > 1.75f);

            if (isOutlier) {
                // Blend spatial median with global camera motion model to seamlessly repair tile
                const float repairedX = (nbCount >= 3 && modelValid) ? (0.55f * medX + 0.45f * modelDx) : (nbCount >= 3 ? medX : modelDx);
                const float repairedY = (nbCount >= 3 && modelValid) ? (0.55f * medY + 0.45f * modelDy) : (nbCount >= 3 ? medY : modelDy);
                tileVectors[idx].dx = clampf(repairedX, -64.0f, 64.0f);
                tileVectors[idx].dy = clampf(repairedY, -64.0f, 64.0f);
                tileVectors[idx].isInvalid = 0;
            } else {
                // Mild spatial regularization only when local tile jitters slightly off consensus
                if (medDev > 0.65f && nbCount >= 4) {
                    tileVectors[idx].dx = 0.75f * mv.dx + 0.25f * medX;
                    tileVectors[idx].dy = 0.75f * mv.dy + 0.25f * medY;
                }
                inlierCount += 1;
                inlierSadSum += static_cast<double>(mv.sadError);
            }
        }
    }

    const float validRatio = static_cast<float>(inlierCount) / static_cast<float>(std::max<int32_t>(1, totalTiles));
    const float meanSad = (inlierCount > 0)
        ? static_cast<float>(inlierSadSum / static_cast<double>(inlierCount))
        : static_cast<float>(sadSum / static_cast<double>(std::max<int32_t>(1, initialValid)));

    stats.validTileRatio = validRatio;
    stats.meanAlignmentError = meanSad;
    stats.globalShiftX = static_cast<float>(px[0]);
    stats.globalShiftY = static_cast<float>(py[0]);
    stats.isReliable = (validRatio >= 0.22f && meanSad <= 0.19f);
    return stats;
}

float noc_us_estimate_mad_sigma(
    const uint32_t* histogram128,
    uint32_t validSampleCount,
    float isoValue
) {
    // ISO-based baseline sensor noise floor
    const float safeISO = clampf(isoValue, 32.0f, 6400.0f);
    const float isoPrior = clampf(0.0085f + 0.0045f * std::sqrt(safeISO / 100.0f), 0.008f, 0.032f);

    if (!histogram128 || validSampleCount < 64) {
        return isoPrior;
    }

    const uint32_t halfCount = validSampleCount / 2;
    uint32_t cumulative = 0;
    uint32_t medianBin = 10;
    for (uint32_t i = 0; i < 128; ++i) {
        cumulative += histogram128[i];
        if (cumulative >= halfCount) {
            medianBin = i;
            break;
        }
    }

    // Each bin corresponds to 0.001 residual; sigma = 1.4826 * MAD
    const float madResidual = (static_cast<float>(medianBin) + 0.5f) * 0.001f;
    const float madSigma = 1.4826f * madResidual;
    const float blended = 0.70f * madSigma + 0.30f * isoPrior;
    return clampf(blended, 0.0065f, 0.038f);
}

void noc_uw_analyze_scene_bgra_out(
    const uint8_t* srcBase,
    int32_t width,
    int32_t height,
    int32_t rowBytes,
    float* outArchStrength,
    float* outPeriphDensity,
    float* outRecommendedK
) {
    const NOCUltraWideSceneMetrics m = noc_uw_analyze_scene_bgra(srcBase, width, height, rowBytes);
    if (outArchStrength) *outArchStrength = m.architecturalLineStrength;
    if (outPeriphDensity) *outPeriphDensity = m.peripheralDetailDensity;
    if (outRecommendedK) *outRecommendedK = m.recommendedK;
}

void noc_uw_render_lanczos3_rgba8_rows_flat(
    const uint8_t* srcRGBA,
    int32_t srcWidth,
    int32_t srcHeight,
    int32_t srcRowBytes,
    uint8_t* dstRGBA,
    int32_t dstWidth,
    int32_t dstHeight,
    int32_t dstRowBytes,
    float zoomFactor,
    float architecturalRigidity,
    float rollRadians,
    float zoomScale,
    float shakeNormX,
    float shakeNormY,
    int32_t rowStart,
    int32_t rowEnd
) {
    const NOCHorizonTransformParams h{rollRadians, zoomScale, shakeNormX, shakeNormY};
    noc_uw_render_lanczos3_rgba8_rows(
        srcRGBA, srcWidth, srcHeight, srcRowBytes,
        dstRGBA, dstWidth, dstHeight, dstRowBytes,
        zoomFactor, architecturalRigidity, h,
        rowStart, rowEnd
    );
}

bool noc_us_regularize_motion_field_out(
    void* tileVectorsRaw,
    int32_t numTilesX,
    int32_t numTilesY,
    float* outValidTileRatio,
    float* outMeanAlignmentError,
    float* outGlobalShiftX,
    float* outGlobalShiftY
) {
    auto* ptr = static_cast<NOCTileMotionVector*>(tileVectorsRaw);
    const NOCMotionFieldStats s = noc_us_regularize_motion_field(ptr, numTilesX, numTilesY);
    if (outValidTileRatio) *outValidTileRatio = s.validTileRatio;
    if (outMeanAlignmentError) *outMeanAlignmentError = s.meanAlignmentError;
    if (outGlobalShiftX) *outGlobalShiftX = s.globalShiftX;
    if (outGlobalShiftY) *outGlobalShiftY = s.globalShiftY;
    return s.isReliable;
}

void noc_uw_resolve_params_out(
    float zoomFactor,
    float architecturalRigidity,
    float* outK,
    float* outInvTanhK,
    float* outProgress
) {
    const float progress = clampf((1.0f - zoomFactor) / 0.5f, 0.0f, 1.0f);
    const float k = resolveRectilinearK(zoomFactor, architecturalRigidity);
    const float invTanhK = (k > 1e-4f) ? (1.0f / std::tanh(k)) : 1.0f;
    if (outK) *outK = k;
    if (outInvTanhK) *outInvTanhK = invTanhK;
    if (outProgress) *outProgress = progress;
}

void noc_us_match_exposure_bgra_out(
    const uint8_t* refBGRA,
    const uint8_t* secBGRA,
    int32_t width,
    int32_t height,
    int32_t refRowBytes,
    int32_t secRowBytes,
    float* outGain,
    float* outBias
) {
    if (outGain) *outGain = 1.0f;
    if (outBias) *outBias = 0.0f;
    if (!refBGRA || !secBGRA || width < 16 || height < 16 ||
        refRowBytes < width * 4 || secRowBytes < width * 4) {
        return;
    }

    const int32_t stepX = std::max<int32_t>(1, width / 56);
    const int32_t stepY = std::max<int32_t>(1, height / 42);

    std::vector<float> ratios;
    ratios.reserve(2500);
    std::vector<float> shadowDiffs;
    shadowDiffs.reserve(1000);

    for (int32_t y = stepY; y < height - stepY; y += stepY) {
        const uint8_t* rRow = refBGRA + static_cast<size_t>(y) * static_cast<size_t>(refRowBytes);
        const uint8_t* sRow = secBGRA + static_cast<size_t>(y) * static_cast<size_t>(secRowBytes);
        for (int32_t x = stepX; x < width - stepX; x += stepX) {
            const size_t off = static_cast<size_t>(x) * 4;
            const float rLuma = (0.0722f * static_cast<float>(rRow[off + 0]) +
                                 0.7152f * static_cast<float>(rRow[off + 1]) +
                                 0.2126f * static_cast<float>(rRow[off + 2])) * (1.0f / 255.0f);
            const float sLuma = (0.0722f * static_cast<float>(sRow[off + 0]) +
                                 0.7152f * static_cast<float>(sRow[off + 1]) +
                                 0.2126f * static_cast<float>(sRow[off + 2])) * (1.0f / 255.0f);

            // Use unsaturated midtones for multiplicative gain matching
            if (rLuma >= 0.14f && rLuma <= 0.86f && sLuma >= 0.12f && sLuma <= 0.88f) {
                const float ratio = rLuma / sLuma;
                if (ratio >= 0.72f && ratio <= 1.38f) {
                    ratios.push_back(ratio);
                }
            } else if (rLuma >= 0.02f && rLuma < 0.18f && sLuma >= 0.02f && sLuma < 0.22f) {
                const float diff = rLuma - sLuma;
                if (std::fabs(diff) <= 0.08f) {
                    shadowDiffs.push_back(diff);
                }
            }
        }
    }

    float gain = 1.0f;
    if (ratios.size() >= 32) {
        std::sort(ratios.begin(), ratios.end());
        const size_t lo = ratios.size() / 4;
        const size_t hi = (ratios.size() * 3) / 4;
        double sum = 0.0;
        for (size_t i = lo; i < hi; ++i) {
            sum += static_cast<double>(ratios[i]);
        }
        gain = clampf(static_cast<float>(sum / static_cast<double>(std::max<size_t>(1, hi - lo))), 0.88f, 1.15f);
    }

    float bias = 0.0f;
    if (shadowDiffs.size() >= 24) {
        std::sort(shadowDiffs.begin(), shadowDiffs.end());
        const float medDiff = shadowDiffs[shadowDiffs.size() / 2];
        // Residual black-level bias after multiplicative gain
        bias = clampf(medDiff - (gain - 1.0f) * 0.10f, -0.025f, 0.025f);
    }

    if (outGain) *outGain = gain;
    if (outBias) *outBias = bias;
}

void noc_us_enhance_superres_bgra_rows(
    const uint8_t* srcBGRA,
    int32_t width,
    int32_t height,
    int32_t srcRowBytes,
    uint8_t* dstBGRA,
    int32_t dstRowBytes,
    float clarityStrength,
    float shadowRecovery,
    int32_t rowStart,
    int32_t rowEnd
) {
    if (!srcBGRA || !dstBGRA || width < 8 || height < 8 ||
        srcRowBytes < width * 4 || dstRowBytes < width * 4) {
        return;
    }

    const int32_t y0 = clampi(rowStart, 0, height);
    const int32_t y1 = clampi(rowEnd, y0, height);
    if (y0 >= y1) {
        return;
    }

    const float clarity = clampf(clarityStrength, 0.0f, 0.85f);
    const float lift = clampf(shadowRecovery, 0.0f, 0.35f);
    const float inv255 = 1.0f / 255.0f;
    // Edge-preserving bilateral range sigma (~0.085 luma -> prevents halos across hard boundaries)
    const float invTwoSigmaR2 = 1.0f / (2.0f * 0.085f * 0.085f);

    constexpr int32_t kOffX[8] = {-1, 1, 0, 0, -2, 2, 0, 0};
    constexpr int32_t kOffY[8] = {0, 0, -1, 1, 0, 0, -2, 2};
    constexpr float kSpatialW[8] = {1.0f, 1.0f, 1.0f, 1.0f, 0.45f, 0.45f, 0.45f, 0.45f};

    for (int32_t y = y0; y < y1; ++y) {
        const uint8_t* srcRowC = srcBGRA + static_cast<size_t>(y) * static_cast<size_t>(srcRowBytes);
        uint8_t* dstRow = dstBGRA + static_cast<size_t>(y) * static_cast<size_t>(dstRowBytes);

        const uint8_t* rowY[5] = {
            srcBGRA + static_cast<size_t>(clampi(y - 2, 0, height - 1)) * static_cast<size_t>(srcRowBytes),
            srcBGRA + static_cast<size_t>(clampi(y - 1, 0, height - 1)) * static_cast<size_t>(srcRowBytes),
            srcRowC,
            srcBGRA + static_cast<size_t>(clampi(y + 1, 0, height - 1)) * static_cast<size_t>(srcRowBytes),
            srcBGRA + static_cast<size_t>(clampi(y + 2, 0, height - 1)) * static_cast<size_t>(srcRowBytes)
        };

        for (int32_t x = 0; x < width; ++x) {
            const size_t cOff = static_cast<size_t>(x) * 4;
            const float b = static_cast<float>(srcRowC[cOff + 0]) * inv255;
            const float g = static_cast<float>(srcRowC[cOff + 1]) * inv255;
            const float r = static_cast<float>(srcRowC[cOff + 2]) * inv255;

            const float lumaC = 0.2126f * r + 0.7152f * g + 0.0722f * b;

            // 1. Edge-preserving bilateral local mean (no cross-boundary dark halo bleeding!)
            float wSum = 1.0f;
            float lumaSum = lumaC;
            for (int k = 0; k < 8; ++k) {
                const int32_t nx = clampi(x + kOffX[k], 0, width - 1);
                const uint8_t* nRow = rowY[kOffY[k] + 2];
                const size_t nOff = static_cast<size_t>(nx) * 4;
                const float nLuma = (0.0722f * static_cast<float>(nRow[nOff + 0]) +
                                     0.7152f * static_cast<float>(nRow[nOff + 1]) +
                                     0.2126f * static_cast<float>(nRow[nOff + 2])) * inv255;
                const float dl = nLuma - lumaC;
                const float rw = std::exp(-(dl * dl) * invTwoSigmaR2);
                const float w = kSpatialW[k] * rw;
                lumaSum += nLuma * w;
                wSum += w;
            }
            const float bilateralMean = lumaSum / wSum;
            const float detail = lumaC - bilateralMean;

            // 2. Noise-gated & asymmetric shadow-safe micro-clarity delta
            const float absD = std::fabs(detail);
            float delta = 0.0f;
            if (clarity > 1e-4f && absD > 0.0045f) {
                const float gate = clampf((absD - 0.0045f) / 0.014f, 0.0f, 1.0f);
                const float smoothGate = gate * gate * (3.0f - 2.0f * gate);
                // Protect shadows from darkening on the negative edge side ("tối mấy chỗ" prevention!)
                const float shadowT = clampf((lumaC - 0.06f) / 0.36f, 0.0f, 1.0f);
                const float negGuard = 0.24f + 0.56f * shadowT;
                const float signedScale = (detail < 0.0f) ? negGuard : 1.0f;
                delta = clampf(detail * clarity * smoothGate * signedScale, -0.028f, 0.052f);
            }

            // 3. Natural shadow toe lift (zero at black=0 and zero in highlights -> crisp, bright, deep blacks)
            float shadowBoost = 0.0f;
            if (lift > 1e-4f && lumaC > 0.008f && lumaC < 0.55f) {
                const float oneMinus = 1.0f - lumaC;
                shadowBoost = lift * lumaC * oneMinus * oneMinus * oneMinus;
            }

            const float targetLuma = clampf(lumaC + delta + shadowBoost, 0.0f, 1.0f);

            // Hue-preserving luminance ratio scaling blended gently with additive luma to avoid clipping neon chroma
            float outR = r;
            float outG = g;
            float outB = b;
            if (lumaC > 0.015f) {
                const float scale = clampf(targetLuma / lumaC, 0.84f, 1.24f);
                const float addD = targetLuma - lumaC;
                outR = 0.65f * (r * scale) + 0.35f * (r + addD);
                outG = 0.65f * (g * scale) + 0.35f * (g + addD);
                outB = 0.65f * (b * scale) + 0.35f * (b + addD);
            } else {
                const float addD = targetLuma - lumaC;
                outR = r + addD;
                outG = g + addD;
                outB = b + addD;
            }

            dstRow[cOff + 0] = floatToU8(outB * 255.0f);
            dstRow[cOff + 1] = floatToU8(outG * 255.0f);
            dstRow[cOff + 2] = floatToU8(outR * 255.0f);
            dstRow[cOff + 3] = 255;
        }
    }
}

// ============================================================================
// 3. Sub-Pixel Perspective & Curved QR Border Refiner (C++20 NEON, Zero Heap)
// ============================================================================
namespace {

struct QRVec2 {
    float x;
    float y;
};

static inline QRVec2 qrAdd(QRVec2 a, QRVec2 b) { return {a.x + b.x, a.y + b.y}; }
static inline QRVec2 qrSub(QRVec2 a, QRVec2 b) { return {a.x - b.x, a.y - b.y}; }
static inline QRVec2 qrMul(QRVec2 a, float s) { return {a.x * s, a.y * s}; }
static inline float qrDot(QRVec2 a, QRVec2 b) { return a.x * b.x + a.y * b.y; }
static inline float qrCross(QRVec2 a, QRVec2 b) { return a.x * b.y - a.y * b.x; }
static inline float qrLen(QRVec2 a) { return std::sqrt(a.x * a.x + a.y * a.y); }

static inline float sampleLumaBilinear(
    const uint8_t* luma,
    int32_t width,
    int32_t height,
    int32_t rowBytes,
    float fx,
    float fy
) {
    const float cx = clampf(fx, 0.0f, static_cast<float>(width - 1));
    const float cy = clampf(fy, 0.0f, static_cast<float>(height - 1));
    const int32_t x0 = static_cast<int32_t>(cx);
    const int32_t y0 = static_cast<int32_t>(cy);
    const int32_t x1 = std::min<int32_t>(x0 + 1, width - 1);
    const int32_t y1 = std::min<int32_t>(y0 + 1, height - 1);
    const float tx = cx - static_cast<float>(x0);
    const float ty = cy - static_cast<float>(y0);

    const uint8_t* r0 = luma + static_cast<size_t>(y0) * static_cast<size_t>(rowBytes);
    const uint8_t* r1 = luma + static_cast<size_t>(y1) * static_cast<size_t>(rowBytes);
    const float v00 = static_cast<float>(r0[x0]);
    const float v10 = static_cast<float>(r0[x1]);
    const float v01 = static_cast<float>(r1[x0]);
    const float v11 = static_cast<float>(r1[x1]);

    const float top = v00 + (v10 - v00) * tx;
    const float bot = v01 + (v11 - v01) * tx;
    return top + (bot - top) * ty;
}

static inline bool intersectLines2D(
    QRVec2 p1, QRVec2 d1,
    QRVec2 p2, QRVec2 d2,
    QRVec2* outPt
) {
    const float denom = qrCross(d1, d2);
    if (std::fabs(denom) < 1e-5f) {
        return false;
    }
    const QRVec2 diff = qrSub(p2, p1);
    const float t = qrCross(diff, d2) / denom;
    if (!std::isfinite(t)) {
        return false;
    }
    *outPt = qrAdd(p1, qrMul(d1, t));
    return std::isfinite(outPt->x) && std::isfinite(outPt->y);
}

static inline bool isConvexConsistentWinding(const QRVec2 q[4]) {
    float firstSign = 0.0f;
    for (int i = 0; i < 4; ++i) {
        const QRVec2 e1 = qrSub(q[(i + 1) & 3], q[i]);
        const QRVec2 e2 = qrSub(q[(i + 2) & 3], q[(i + 1) & 3]);
        const float c = qrCross(e1, e2);
        if (std::fabs(c) < 1e-2f) return false;
        if (firstSign == 0.0f) {
            firstSign = c;
        } else if ((c > 0.0f) != (firstSign > 0.0f)) {
            return false;
        }
    }
    return firstSign != 0.0f;
}

static inline void expandQuadQuietZone(
    const QRVec2 baseQ[4],
    const float edgeSagitta[4],
    float expandFraction,
    int32_t width,
    int32_t height,
    float* outQuadXY8,
    float* outCtrlXY8
) {
    QRVec2 centroid{
        0.25f * (baseQ[0].x + baseQ[1].x + baseQ[2].x + baseQ[3].x),
        0.25f * (baseQ[0].y + baseQ[1].y + baseQ[2].y + baseQ[3].y)
    };

    float avgLen = 0.0f;
    QRVec2 edgeDir[4];
    QRVec2 edgeNorm[4];
    for (int e = 0; e < 4; ++e) {
        const QRVec2 a = baseQ[e];
        const QRVec2 b = baseQ[(e + 1) & 3];
        const QRVec2 d = qrSub(b, a);
        const float len = std::max(1.0f, qrLen(d));
        avgLen += 0.25f * len;
        edgeDir[e] = {d.x / len, d.y / len};
        QRVec2 n{-edgeDir[e].y, edgeDir[e].x};
        const QRVec2 mid = qrMul(qrAdd(a, b), 0.5f);
        if (qrDot(n, qrSub(mid, centroid)) < 0.0f) {
            n = {-n.x, -n.y};
        }
        edgeNorm[e] = n;
    }

    const float padPx = clampf(avgLen * clampf(expandFraction, 0.0f, 0.12f), 0.0f, 0.12f * avgLen);
    QRVec2 expanded[4];
    for (int i = 0; i < 4; ++i) {
        const int prevE = (i + 3) & 3;
        const int nextE = i;
        const QRVec2 pPrev = qrAdd(baseQ[prevE], qrMul(edgeNorm[prevE], padPx));
        const QRVec2 pNext = qrAdd(baseQ[nextE], qrMul(edgeNorm[nextE], padPx));
        QRVec2 inter{};
        if (intersectLines2D(pPrev, edgeDir[prevE], pNext, edgeDir[nextE], &inter)) {
            expanded[i] = inter;
        } else {
            QRVec2 avgN = qrAdd(edgeNorm[prevE], edgeNorm[nextE]);
            const float nLen = std::max(1e-4f, qrLen(avgN));
            expanded[i] = qrAdd(baseQ[i], qrMul(avgN, padPx / nLen));
        }
        expanded[i].x = clampf(expanded[i].x, 1.0f, static_cast<float>(width - 2));
        expanded[i].y = clampf(expanded[i].y, 1.0f, static_cast<float>(height - 2));
    }

    for (int i = 0; i < 4; ++i) {
        outQuadXY8[i * 2 + 0] = expanded[i].x;
        outQuadXY8[i * 2 + 1] = expanded[i].y;
        const QRVec2 a = expanded[i];
        const QRVec2 b = expanded[(i + 1) & 3];
        const QRVec2 mid = qrMul(qrAdd(a, b), 0.5f);
        // Quadratic Bezier B(0.5) = 0.25*A + 0.5*C + 0.25*B -> C = M + 2 * sagitta * outwardNormal
        const QRVec2 ctrl = qrAdd(mid, qrMul(edgeNorm[i], 2.0f * edgeSagitta[i]));
        outCtrlXY8[i * 2 + 0] = clampf(ctrl.x, 1.0f, static_cast<float>(width - 2));
        outCtrlXY8[i * 2 + 1] = clampf(ctrl.y, 1.0f, static_cast<float>(height - 2));
    }
}

struct FittedEdgeResult {
    bool valid = false;
    float intercept = 0.0f; // normal displacement at midpoint u = 0
    float slope = 0.0f;     // normal displacement slope per unit u in [-0.5, 0.5]
    float sagitta = 0.0f;   // signed midpoint bulge along outward normal (0 for straight edge)
    float inlierRatio = 0.0f;
    bool curved = false;
};

static FittedEdgeResult fitSingleQREdge(
    const uint8_t* luma,
    int32_t width,
    int32_t height,
    int32_t rowBytes,
    QRVec2 ptA,
    QRVec2 ptB,
    QRVec2 outwardNorm,
    float edgeLen,
    float searchHalf
) {
    FittedEdgeResult out{};
    constexpr int kNumRays = 24;
    float sampleU[kNumRays];
    float sampleD[kNumRays];
    float sampleW[kNumRays];
    int validCount = 0;

    // 1. Sample 24 normal profiles along [0.08, 0.92] avoiding the noisy 8% corner junction
    const int halfSteps = std::max(6, std::min(36, static_cast<int>(std::round(searchHalf * 2.0f))));
    const int profileLen = halfSteps * 2 + 1; // step = 0.5 px
    float profile[75] = {};
    float grad[75] = {};

    // Estimate expected sign of transition across edge (interior vs exterior brightness)
    float innerSum = 0.0f;
    float outerSum = 0.0f;
    for (int k = 0; k < 8; ++k) {
        const float t = 0.14f + 0.72f * (static_cast<float>(k) / 7.0f);
        const QRVec2 base{ptA.x + (ptB.x - ptA.x) * t, ptA.y + (ptB.y - ptA.y) * t};
        const QRVec2 pIn = qrAdd(base, qrMul(outwardNorm, -std::max(3.0f, searchHalf * 0.55f)));
        const QRVec2 pOut = qrAdd(base, qrMul(outwardNorm, std::max(3.0f, searchHalf * 0.55f)));
        innerSum += sampleLumaBilinear(luma, width, height, rowBytes, pIn.x, pIn.y);
        outerSum += sampleLumaBilinear(luma, width, height, rowBytes, pOut.x, pOut.y);
    }
    const float polaritySign = (outerSum >= innerSum) ? 1.0f : -1.0f; // +1: dark QR on bright quiet-zone
    const float invSigma2 = 1.0f / std::max(4.0f, (0.68f * searchHalf) * (0.68f * searchHalf));

    for (int r = 0; r < kNumRays; ++r) {
        const float t = 0.08f + 0.84f * (static_cast<float>(r) / static_cast<float>(kNumRays - 1));
        const QRVec2 base{ptA.x + (ptB.x - ptA.x) * t, ptA.y + (ptB.y - ptA.y) * t};

        for (int i = 0; i < profileLen; ++i) {
            const float s = static_cast<float>(i - halfSteps) * 0.5f;
            const float sx = base.x + outwardNorm.x * s;
            const float sy = base.y + outwardNorm.y * s;
            profile[i] = sampleLumaBilinear(luma, width, height, rowBytes, sx, sy);
        }

        // 5-tap Scharr-weighted directional derivative along outward normal
        int bestIdx = -1;
        float bestScore = 0.0f;
        float bestRawGrad = 0.0f;
        for (int i = 2; i < profileLen - 2; ++i) {
            const float d1 = profile[i + 1] - profile[i - 1];
            const float d2 = profile[i + 2] - profile[i - 2];
            const float g = (2.0f * d1 + d2) * (1.0f / 6.0f) * polaritySign;
            grad[i] = g;
            if (g <= 12.0f) continue;
            const float s = static_cast<float>(i - halfSteps) * 0.5f;
            const float distWeight = std::exp(-0.5f * s * s * invSigma2);
            const float score = g * distWeight;
            if (score > bestScore) {
                bestScore = score;
                bestRawGrad = g;
                bestIdx = i;
            }
        }

        if (bestIdx >= 3 && bestIdx < profileLen - 3 && bestRawGrad >= 14.0f) {
            // Parabolic sub-pixel peak refinement
            const float gPrev = grad[bestIdx - 1];
            const float gMid = grad[bestIdx];
            const float gNext = grad[bestIdx + 1];
            const float denom = gPrev - 2.0f * gMid + gNext;
            float subStep = 0.0f;
            if (std::fabs(denom) > 1e-4f) {
                subStep = clampf(0.5f * (gPrev - gNext) / denom, -0.5f, 0.5f);
            }
            const float dPx = (static_cast<float>(bestIdx - halfSteps) + subStep) * 0.5f;
            sampleU[validCount] = t - 0.5f;
            sampleD[validCount] = dPx;
            sampleW[validCount] = clampf(bestRawGrad / 80.0f, 0.35f, 2.0f);
            validCount += 1;
        }
    }

    if (validCount < 8) {
        return out;
    }

    // 2. Deterministic 2-point exhaustive RANSAC consensus for straight line d(u) = a + b*u
    const float inlierThresh = clampf(0.018f * edgeLen, 1.15f, 2.8f);
    int bestInliers = 0;
    float bestA = 0.0f;
    float bestB = 0.0f;
    for (int i = 0; i < validCount; ++i) {
        for (int j = i + 1; j < validCount; ++j) {
            const float du = sampleU[j] - sampleU[i];
            if (std::fabs(du) < 0.14f) continue;
            const float b = (sampleD[j] - sampleD[i]) / du;
            if (std::fabs(b) > edgeLen * 0.25f) continue;
            const float a = sampleD[i] - b * sampleU[i];
            int count = 0;
            for (int k = 0; k < validCount; ++k) {
                const float err = std::fabs(sampleD[k] - (a + b * sampleU[k]));
                if (err <= inlierThresh) count += 1;
            }
            if (count > bestInliers) {
                bestInliers = count;
                bestA = a;
                bestB = b;
            }
        }
    }

    if (bestInliers < 7) {
        return out;
    }

    // 3. Weighted least-squares refinement of straight line over RANSAC inliers
    double sw = 0.0, su = 0.0, suu = 0.0, sd = 0.0, sud = 0.0;
    int inlierCount = 0;
    bool isInlier[kNumRays] = {};
    for (int k = 0; k < validCount; ++k) {
        const float err = std::fabs(sampleD[k] - (bestA + bestB * sampleU[k]));
        if (err <= inlierThresh * 1.45f) {
            isInlier[k] = true;
            inlierCount += 1;
            const double w = static_cast<double>(sampleW[k]);
            const double u = static_cast<double>(sampleU[k]);
            const double d = static_cast<double>(sampleD[k]);
            sw += w;
            su += w * u;
            suu += w * u * u;
            sd += w * d;
            sud += w * u * d;
        }
    }

    const double detL = sw * suu - su * su;
    if (inlierCount < 7 || std::fabs(detL) < 1e-8) {
        return out;
    }
    const float lineA = static_cast<float>((suu * sd - su * sud) / detL);
    const float lineB = static_cast<float>((sw * sud - su * sd) / detL);

    double lineSqErr = 0.0;
    for (int k = 0; k < validCount; ++k) {
        if (!isInlier[k]) continue;
        const double e = static_cast<double>(sampleD[k] - (lineA + lineB * sampleU[k]));
        lineSqErr += e * e;
    }
    const double lineRMS = std::sqrt(lineSqErr / static_cast<double>(inlierCount));

    // 4. Optional Quadratic Curve Fit d(u) = c0 + c1*u + c2*(u^2 - 0.25) so endpoints at u=+-0.5 stay exact!
    // At u = +-0.5: (u^2 - 0.25) == 0 -> curve passes through corners; at u = 0: displacement bulge = -0.25 * c2.
    double m00 = 0.0, m01 = 0.0, m02 = 0.0, m11 = 0.0, m12 = 0.0, m22 = 0.0;
    double rhs0 = 0.0, rhs1 = 0.0, rhs2 = 0.0;
    for (int k = 0; k < validCount; ++k) {
        // Include points within generous curve envelope so curved surfaces aren't clipped by straight-line RANSAC
        const float errFromLine = std::fabs(sampleD[k] - (lineA + lineB * sampleU[k]));
        if (errFromLine > std::max(inlierThresh * 2.8f, edgeLen * 0.085f)) continue;
        const double w = static_cast<double>(sampleW[k]);
        const double u = static_cast<double>(sampleU[k]);
        const double q = u * u - 0.25;
        const double d = static_cast<double>(sampleD[k]);
        m00 += w;
        m01 += w * u;
        m02 += w * q;
        m11 += w * u * u;
        m12 += w * u * q;
        m22 += w * q * q;
        rhs0 += w * d;
        rhs1 += w * u * d;
        rhs2 += w * q * d;
    }
    m00 += 1e-4;
    m11 += 1e-4;
    m22 += 1e-4;

    const double det3 =
        m00 * (m11 * m22 - m12 * m12) -
        m01 * (m01 * m22 - m12 * m02) +
        m02 * (m01 * m12 - m11 * m02);

    float finalA = lineA;
    float finalB = lineB;
    float finalSagitta = 0.0f;
    bool usedCurve = false;

    if (std::fabs(det3) > 1e-9 && validCount >= 12) {
        const double invDet = 1.0 / det3;
        const double c0 = invDet * (
            rhs0 * (m11 * m22 - m12 * m12) -
            m01 * (rhs1 * m22 - m12 * rhs2) +
            m02 * (rhs1 * m12 - m11 * rhs2)
        );
        const double c1 = invDet * (
            m00 * (rhs1 * m22 - m12 * rhs2) -
            rhs0 * (m01 * m22 - m12 * m02) +
            m02 * (m01 * rhs2 - rhs1 * m02)
        );
        const double c2 = invDet * (
            m00 * (m11 * rhs2 - rhs1 * m12) -
            m01 * (m01 * rhs2 - rhs1 * m02) +
            rhs0 * (m01 * m12 - m11 * m02)
        );

        double quadSqErr = 0.0;
        int quadInliers = 0;
        for (int k = 0; k < validCount; ++k) {
            const double u = static_cast<double>(sampleU[k]);
            const double pred = c0 + c1 * u + c2 * (u * u - 0.25);
            const double err = std::fabs(static_cast<double>(sampleD[k]) - pred);
            if (err <= static_cast<double>(inlierThresh * 1.45f)) {
                quadSqErr += err * err;
                quadInliers += 1;
            }
        }
        const double quadRMS = (quadInliers > 0) ? std::sqrt(quadSqErr / static_cast<double>(quadInliers)) : 99.0;
        const float candSagitta = static_cast<float>(-0.25 * c2);
        const float maxAllowedSagitta = std::min(16.0f, edgeLen * 0.085f);

        // Accept curved fit only if genuine curvature beats straight-line fit clearly & stays physically smooth
        if (quadInliers >= std::max(10, inlierCount) &&
            std::fabs(candSagitta) >= 1.45f &&
            std::fabs(candSagitta) <= maxAllowedSagitta &&
            quadRMS < lineRMS * 0.78) {
            finalA = static_cast<float>(c0);
            finalB = static_cast<float>(c1);
            finalSagitta = candSagitta;
            usedCurve = true;
            inlierCount = quadInliers;
        }
    }

    out.valid = true;
    out.intercept = clampf(finalA, -searchHalf, searchHalf);
    out.slope = clampf(finalB, -edgeLen * 0.22f, edgeLen * 0.22f);
    out.sagitta = finalSagitta;
    out.inlierRatio = static_cast<float>(inlierCount) / static_cast<float>(kNumRays);
    out.curved = usedCurve;
    return out;
}

} // namespace

bool noc_qr_refine_contour_luma(
    const uint8_t* luma,
    int32_t width,
    int32_t height,
    int32_t rowBytes,
    const float* inQuadXY8,
    float quietZoneExpandFraction,
    float* outQuadXY8,
    float* outCtrlXY8,
    float* outConfidence,
    bool* outUsedCurve
) {
    if (outConfidence) *outConfidence = 0.0f;
    if (outUsedCurve) *outUsedCurve = false;
    if (!inQuadXY8 || !outQuadXY8 || !outCtrlXY8 || width < 16 || height < 16) {
        return false;
    }

    QRVec2 initQ[4];
    for (int i = 0; i < 4; ++i) {
        initQ[i] = {
            clampf(inQuadXY8[i * 2 + 0], 1.0f, static_cast<float>(width - 2)),
            clampf(inQuadXY8[i * 2 + 1], 1.0f, static_cast<float>(height - 2))
        };
    }

    const float zeroSag[4] = {0.0f, 0.0f, 0.0f, 0.0f};
    if (!luma || rowBytes < width || !isConvexConsistentWinding(initQ)) {
        expandQuadQuietZone(initQ, zeroSag, quietZoneExpandFraction, width, height, outQuadXY8, outCtrlXY8);
        return false;
    }

    QRVec2 centroid{
        0.25f * (initQ[0].x + initQ[1].x + initQ[2].x + initQ[3].x),
        0.25f * (initQ[0].y + initQ[1].y + initQ[2].y + initQ[3].y)
    };

    float edgeLen[4];
    QRVec2 edgeDir[4];
    QRVec2 edgeNorm[4];
    float minEdgeLen = 1e9f;
    for (int e = 0; e < 4; ++e) {
        const QRVec2 a = initQ[e];
        const QRVec2 b = initQ[(e + 1) & 3];
        const QRVec2 d = qrSub(b, a);
        const float len = qrLen(d);
        if (len < 22.0f) {
            expandQuadQuietZone(initQ, zeroSag, quietZoneExpandFraction, width, height, outQuadXY8, outCtrlXY8);
            return false;
        }
        edgeLen[e] = len;
        minEdgeLen = std::min(minEdgeLen, len);
        edgeDir[e] = {d.x / len, d.y / len};
        QRVec2 n{-edgeDir[e].y, edgeDir[e].x};
        const QRVec2 mid = qrMul(qrAdd(a, b), 0.5f);
        if (qrDot(n, qrSub(mid, centroid)) < 0.0f) {
            n = {-n.x, -n.y};
        }
        edgeNorm[e] = n;
    }

    const float searchHalf = clampf(0.11f * minEdgeLen, 4.0f, 16.0f);
    FittedEdgeResult fits[4];
    QRVec2 refinedP0[4];
    QRVec2 refinedDir[4];
    float sagitta[4] = {0.0f, 0.0f, 0.0f, 0.0f};
    float confidenceSum = 0.0f;
    int validEdges = 0;
    bool anyCurved = false;

    for (int e = 0; e < 4; ++e) {
        fits[e] = fitSingleQREdge(
            luma, width, height, rowBytes,
            initQ[e], initQ[(e + 1) & 3], edgeNorm[e], edgeLen[e], searchHalf
        );
        if (fits[e].valid && fits[e].inlierRatio >= 0.42f) {
            const QRVec2 pA = qrAdd(initQ[e], qrMul(edgeNorm[e], fits[e].intercept - 0.5f * fits[e].slope));
            const QRVec2 pB = qrAdd(initQ[(e + 1) & 3], qrMul(edgeNorm[e], fits[e].intercept + 0.5f * fits[e].slope));
            const QRVec2 d = qrSub(pB, pA);
            const float dLen = std::max(1.0f, qrLen(d));
            refinedP0[e] = pA;
            refinedDir[e] = {d.x / dLen, d.y / dLen};
            sagitta[e] = fits[e].sagitta;
            confidenceSum += fits[e].inlierRatio;
            validEdges += 1;
            if (fits[e].curved) anyCurved = true;
        } else {
            refinedP0[e] = initQ[e];
            refinedDir[e] = edgeDir[e];
            sagitta[e] = 0.0f;
        }
    }

    const float avgConf = confidenceSum * 0.25f;
    if (outConfidence) *outConfidence = avgConf;

    if (validEdges < 3 || avgConf < 0.42f) {
        expandQuadQuietZone(initQ, zeroSag, quietZoneExpandFraction, width, height, outQuadXY8, outCtrlXY8);
        return false;
    }

    // Reconstruct refined corners from adjacent fitted lines
    QRVec2 refinedQ[4];
    const float maxCornerShift = std::max(6.0f, minEdgeLen * 0.16f);
    for (int i = 0; i < 4; ++i) {
        const int prevE = (i + 3) & 3;
        const int nextE = i;
        QRVec2 inter{};
        if (!intersectLines2D(refinedP0[prevE], refinedDir[prevE], refinedP0[nextE], refinedDir[nextE], &inter) ||
            qrLen(qrSub(inter, initQ[i])) > maxCornerShift) {
            expandQuadQuietZone(initQ, zeroSag, quietZoneExpandFraction, width, height, outQuadXY8, outCtrlXY8);
            return false;
        }
        refinedQ[i] = inter;
    }

    if (!isConvexConsistentWinding(refinedQ)) {
        expandQuadQuietZone(initQ, zeroSag, quietZoneExpandFraction, width, height, outQuadXY8, outCtrlXY8);
        return false;
    }

    if (outUsedCurve) *outUsedCurve = anyCurved;
    expandQuadQuietZone(refinedQ, sagitta, quietZoneExpandFraction, width, height, outQuadXY8, outCtrlXY8);
    return true;
}

bool noc_qr_estimate_barcode_likelihood_luma(
    const uint8_t* luma,
    int32_t width,
    int32_t height,
    int32_t rowBytes,
    float* outScore
) {
    if (outScore) *outScore = 0.0f;
    if (!luma || width < 24 || height < 24 || rowBytes < width) {
        return false;
    }

    // 1. Subsampled 256-bin luminance histogram on stack (0 heap allocations) -> adaptive contrast range [p10, p90]
    uint32_t hist[256] = {};
    uint32_t totalSamples = 0;
    for (int32_t y = 0; y < height; y += 2) {
        const uint8_t* row = luma + static_cast<size_t>(y) * static_cast<size_t>(rowBytes);
        for (int32_t x = 0; x < width; x += 2) {
            hist[row[x]] += 1u;
            totalSamples += 1u;
        }
    }
    if (totalSamples < 64u) {
        return false;
    }

    // Use 0.5% / 99.5% quantiles so even a tiny 24x24 QR (~1% dark pixels) on a white sheet is never missed by p10/p90!
    const uint32_t tailCount = std::max(2u, totalSamples / 200u);
    const uint32_t pLowTarget = tailCount;
    const uint32_t pHighTarget = (totalSamples > tailCount) ? (totalSamples - tailCount) : totalSamples;
    uint32_t acc = 0;
    int32_t pLow = 0;
    int32_t pHigh = 255;
    bool gotLow = false;
    for (int32_t v = 0; v < 256; ++v) {
        acc += hist[v];
        if (!gotLow && acc >= pLowTarget) {
            pLow = v;
            gotLow = true;
        }
        if (acc >= pHighTarget) {
            pHigh = v;
            break;
        }
    }

    const int32_t dynRange = pHigh - pLow;
    if (dynRange < 22) {
        return false;
    }

    // Adaptive jump threshold: sensitive to dim/glared low-contrast QRs while ignoring smooth shading gradients
    const int32_t edgeThresh = std::max(16, std::min(46, static_cast<int32_t>(static_cast<float>(dynRange) * 0.25f)));
    const int32_t burstWindowPx = 64;

    // 2. Horizontal scanline alternating high-contrast burst detector (step 2 rows)
    int32_t hChecked = 0;
    int32_t hBurstRows = 0;
    for (int32_t y = 1; y < height - 1; y += 2) {
        hChecked += 1;
        const uint8_t* row = luma + static_cast<size_t>(y) * static_cast<size_t>(rowBytes);
        int32_t lastSign = 0;
        int32_t ringPos[4] = {-1000, -1000, -1000, -1000};
        int32_t ringCount = 0;
        bool rowHasBurst = false;

        for (int32_t x = 2; x < width; ++x) {
            const int32_t cur = static_cast<int32_t>(row[x]);
            const int32_t d1 = cur - static_cast<int32_t>(row[x - 1]);
            const int32_t d2 = cur - static_cast<int32_t>(row[x - 2]);
            const int32_t diff = (std::abs(d1) >= std::abs(d2)) ? d1 : d2;
            if (std::abs(diff) >= edgeThresh) {
                const int32_t sign = (diff > 0) ? 1 : -1;
                if (sign != lastSign) {
                    lastSign = sign;
                    ringPos[ringCount & 3] = x;
                    ringCount += 1;
                    if (ringCount >= 4) {
                        const int32_t oldest = ringPos[ringCount & 3];
                        if ((x - oldest) <= burstWindowPx) {
                            rowHasBurst = true;
                            break;
                        }
                    }
                }
            }
        }
        if (rowHasBurst) {
            hBurstRows += 1;
        }
    }

    // 3. Vertical scanline alternating high-contrast burst detector (step 2 cols)
    int32_t vChecked = 0;
    int32_t vBurstCols = 0;
    const size_t stride = static_cast<size_t>(rowBytes);
    for (int32_t x = 1; x < width - 1; x += 2) {
        vChecked += 1;
        int32_t lastSign = 0;
        int32_t ringPos[4] = {-1000, -1000, -1000, -1000};
        int32_t ringCount = 0;
        bool colHasBurst = false;

        for (int32_t y = 2; y < height; ++y) {
            const int32_t cur = static_cast<int32_t>(luma[static_cast<size_t>(y) * stride + static_cast<size_t>(x)]);
            const int32_t d1 = cur - static_cast<int32_t>(luma[static_cast<size_t>(y - 1) * stride + static_cast<size_t>(x)]);
            const int32_t d2 = cur - static_cast<int32_t>(luma[static_cast<size_t>(y - 2) * stride + static_cast<size_t>(x)]);
            const int32_t diff = (std::abs(d1) >= std::abs(d2)) ? d1 : d2;
            if (std::abs(diff) >= edgeThresh) {
                const int32_t sign = (diff > 0) ? 1 : -1;
                if (sign != lastSign) {
                    lastSign = sign;
                    ringPos[ringCount & 3] = y;
                    ringCount += 1;
                    if (ringCount >= 4) {
                        const int32_t oldest = ringPos[ringCount & 3];
                        if ((y - oldest) <= burstWindowPx) {
                            colHasBurst = true;
                            break;
                        }
                    }
                }
            }
        }
        if (colHasBurst) {
            vBurstCols += 1;
        }
    }

    if (hChecked <= 0 || vChecked <= 0) {
        return false;
    }

    const float hFrac = static_cast<float>(hBurstRows) / static_cast<float>(hChecked);
    const float vFrac = static_cast<float>(vBurstCols) / static_cast<float>(vChecked);
    const float biAxis = std::min(hFrac, vFrac);
    const float maxAxis = std::max(hFrac, vFrac);

    // 2D QR/Aztec/DataMatrix shows bursts on BOTH axes even when tiny (~10% of patch);
    // 1D barcodes (EAN/UPC/Code128/Code39/PDF417) show dense bursts along one axis (~20%+).
    const float score2D = clampf(biAxis / 0.10f, 0.0f, 1.0f);
    const float score1D = clampf(maxAxis / 0.22f, 0.0f, 1.0f) * 0.85f;
    const float finalScore = std::max(score2D, score1D);
    if (outScore) *outScore = finalScore;
    return finalScore >= 0.30f;
}
