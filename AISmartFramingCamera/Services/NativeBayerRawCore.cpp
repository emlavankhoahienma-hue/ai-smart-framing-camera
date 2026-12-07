//
//  NativeBayerRawCore.cpp
//  AISmartFramingCamera
//
//  C++20 + ARM64 NEON Computational Photography Core for Direct RAW.
//

#include "NativeBayerRawCore.h"

#include <algorithm>
#include <array>
#include <cctype>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

namespace {

using Mat3 = std::array<double, 9>;
using Vec3 = std::array<double, 3>;

static Mat3 mat3Identity() {
    return { 1, 0, 0, 0, 1, 0, 0, 0, 1 };
}

static Mat3 mat3Mul(const Mat3& a, const Mat3& b) {
    Mat3 c{};
    for (int r = 0; r < 3; ++r) {
        for (int col = 0; col < 3; ++col) {
            c[r * 3 + col] =
                a[r * 3 + 0] * b[0 * 3 + col] +
                a[r * 3 + 1] * b[1 * 3 + col] +
                a[r * 3 + 2] * b[2 * 3 + col];
        }
    }
    return c;
}

static Vec3 mat3MulVec(const Mat3& m, const Vec3& v) {
    return {
        m[0] * v[0] + m[1] * v[1] + m[2] * v[2],
        m[3] * v[0] + m[4] * v[1] + m[5] * v[2],
        m[6] * v[0] + m[7] * v[1] + m[8] * v[2]
    };
}

static bool mat3Invert(const Mat3& m, Mat3& out) {
    double c00 =  (m[4] * m[8] - m[5] * m[7]);
    double c01 = -(m[3] * m[8] - m[5] * m[6]);
    double c02 =  (m[3] * m[7] - m[4] * m[6]);
    double c10 = -(m[1] * m[8] - m[2] * m[7]);
    double c11 =  (m[0] * m[8] - m[2] * m[6]);
    double c12 = -(m[0] * m[7] - m[1] * m[6]);
    double c20 =  (m[1] * m[5] - m[2] * m[4]);
    double c21 = -(m[0] * m[5] - m[2] * m[3]);
    double c22 =  (m[0] * m[4] - m[1] * m[3]);

    double det = m[0] * c00 + m[1] * c01 + m[2] * c02;
    if (!std::isfinite(det) || std::fabs(det) < 1e-12) return false;
    double invDet = 1.0 / det;
    out = {
        c00 * invDet, c10 * invDet, c20 * invDet,
        c01 * invDet, c11 * invDet, c21 * invDet,
        c02 * invDet, c12 * invDet, c22 * invDet
    };
    return true;
}

static double illuminantKelvin(int32_t exifIlluminant) {
    switch (exifIlluminant) {
        case 1:  return 5500.0; // Daylight
        case 2:  return 4200.0; // Fluorescent
        case 3:  return 2856.0; // Tungsten
        case 4:  return 5500.0; // Flash
        case 9:  return 5500.0; // Fine weather
        case 10: return 6500.0; // Cloudy
        case 11: return 7500.0; // Shade
        case 12: return 6400.0; // Daylight fluorescent
        case 13: return 5000.0; // Day white fluorescent
        case 14: return 4150.0; // Cool white fluorescent
        case 15: return 3450.0; // White fluorescent
        case 17: return 2856.0; // Standard light A
        case 18: return 4874.0; // Standard light B
        case 19: return 6774.0; // Standard light C
        case 20: return 5503.0; // D55
        case 21: return 6504.0; // D65
        case 22: return 7504.0; // D75
        case 23: return 5003.0; // D50
        case 24: return 3200.0; // ISO studio tungsten
        default: return 5500.0;
    }
}

// Kang et al. (2002) CIE daylight / Planckian chromaticity (x, y) from CCT in [1667K..25000K]
static void cctToXY(double T, double& outX, double& outY) {
    T = std::clamp(T, 1800.0, 22000.0);
    double invT = 1000.0 / T;
    double invT2 = invT * invT;
    double invT3 = invT2 * invT;

    double x = 0.0;
    if (T <= 4000.0) {
        x = -0.2661239 * invT3 - 0.2343589 * invT2 + 0.8776956 * invT + 0.179910;
    } else {
        x = -3.0258469 * invT3 + 2.1070379 * invT2 + 0.2226347 * invT + 0.240390;
    }
    double x2 = x * x;
    double x3 = x2 * x;
    double y = 0.0;
    if (T <= 2222.0) {
        y = -1.1063814 * x3 - 1.34811020 * x2 + 2.18555832 * x - 0.20219683;
    } else if (T <= 4000.0) {
        y = -0.9549476 * x3 - 1.37418593 * x2 + 2.09137015 * x - 0.16748867;
    } else {
        y =  3.0817580 * x3 - 5.87338670 * x2 + 3.75112997 * x - 0.37001483;
    }
    outX = std::clamp(x, 0.15, 0.65);
    outY = std::clamp(y, 0.15, 0.65);
}

// McCamy (1992) + Hernandez-Andres fast CCT approximation from CIE xy
static double xyToCCT(double x, double y) {
    double n = (x - 0.3320) / std::max(0.05, 0.1858 - y);
    double n2 = n * n;
    double n3 = n2 * n;
    double cct = -449.0 * n3 + 3525.0 * n2 - 6823.3 * n + 5520.33;
    if (!std::isfinite(cct) || cct < 1800.0 || cct > 20000.0) {
        cct = 5500.0;
    }
    return std::clamp(cct, 2000.0, 14000.0);
}

static Vec3 xyToXYZ(double x, double y) {
    double safeY = std::max(1e-4, y);
    return { x / safeY, 1.0, (1.0 - x - safeY) / safeY };
}

// Bradford Chromatic Adaptation Matrix from source white XYZ -> destination white XYZ
static Mat3 bradfordAdapt(const Vec3& srcWhiteXYZ, const Vec3& dstWhiteXYZ) {
    static const Mat3 M = {
         0.8951000,  0.2664000, -0.1614000,
        -0.7502000,  1.7135000,  0.0367000,
         0.0389000, -0.0685000,  1.0296000
    };
    static const Mat3 Minv = {
         0.9869929, -0.1470543,  0.1599627,
         0.4323053,  0.5183603,  0.0492912,
        -0.0085287,  0.0400428,  0.9684867
    };
    Vec3 srcCone = mat3MulVec(M, srcWhiteXYZ);
    Vec3 dstCone = mat3MulVec(M, dstWhiteXYZ);
    Mat3 diag = {
        dstCone[0] / std::max(1e-6, srcCone[0]), 0.0, 0.0,
        0.0, dstCone[1] / std::max(1e-6, srcCone[1]), 0.0,
        0.0, 0.0, dstCone[2] / std::max(1e-6, srcCone[2])
    };
    return mat3Mul(Minv, mat3Mul(diag, M));
}

// Standard CIE XYZ (D65) -> Linear Display P3 (D65) 3x3 matrix
static Mat3 xyzD65ToLinearDisplayP3() {
    return {
         2.4934969119, -0.9313836179, -0.4027107845,
        -0.8294889696,  1.7626640603,  0.0236246858,
         0.0358458302, -0.0761723893,  0.9568845240
    };
}

static Mat3 lerpMat3(const Mat3& m1, const Mat3& m2, double t) {
    Mat3 out{};
    double omt = 1.0 - t;
    for (int i = 0; i < 9; ++i) {
        out[i] = m1[i] * omt + m2[i] * t;
    }
    return out;
}

static double miredWeight(double T, double T1, double T2) {
    if (std::fabs(T1 - T2) < 1.0) return 0.5;
    double invT  = 1.0 / std::clamp(T, 1800.0, 22000.0);
    double invT1 = 1.0 / std::clamp(T1, 1800.0, 22000.0);
    double invT2 = 1.0 / std::clamp(T2, 1800.0, 22000.0);
    return std::clamp((invT - invT1) / (invT2 - invT1), 0.0, 1.0);
}

// Solve 3x3 symmetric linear system A * x = b using Gaussian elimination with partial pivoting
static bool solve3x3(double A[3][3], double b[3], double x[3]) {
    double M[3][4];
    for (int r = 0; r < 3; ++r) {
        for (int c = 0; c < 3; ++c) M[r][c] = A[r][c];
        M[r][3] = b[r];
    }
    for (int col = 0; col < 3; ++col) {
        int piv = col;
        double maxV = std::fabs(M[col][col]);
        for (int r = col + 1; r < 3; ++r) {
            if (std::fabs(M[r][col]) > maxV) {
                maxV = std::fabs(M[r][col]);
                piv = r;
            }
        }
        if (maxV < 1e-10) return false;
        if (piv != col) {
            for (int k = col; k < 4; ++k) std::swap(M[col][k], M[piv][k]);
        }
        double invP = 1.0 / M[col][col];
        for (int r = col + 1; r < 3; ++r) {
            double f = M[r][col] * invP;
            for (int k = col; k < 4; ++k) M[r][k] -= f * M[col][k];
        }
    }
    for (int r = 2; r >= 0; --r) {
        double sum = M[r][3];
        for (int c = r + 1; c < 3; ++c) sum -= M[r][c] * x[c];
        x[r] = sum / M[r][r];
        if (!std::isfinite(x[r])) return false;
    }
    return true;
}

} // namespace

extern "C" void nbr_score_bayer_frame_u16(
    const uint16_t* rawBase,
    int32_t width,
    int32_t height,
    int32_t rowBytes,
    int32_t bayerPhase,
    float blackLevelMean,
    float whiteLevel,
    NBRBayerFrameStats* outStats
) {
    if (!outStats) return;
    std::memset(outStats, 0, sizeof(NBRBayerFrameStats));
    if (!rawBase || width < 16 || height < 16 || rowBytes < width * 2) return;

    const int32_t stride = rowBytes / 2;
    const float bl = std::max(0.0f, blackLevelMean);
    const float wl = std::max(bl + 16.0f, whiteLevel > 64.0f ? whiteLevel : 16383.0f);

    // Green site offset within each 2x2 Bayer cell:
    // RGGB(0): G at (1,0) and (0,1) -> row0 green offset = 1
    // GRBG(1): G at (0,0) and (1,1) -> row0 green offset = 0
    // GBRG(2): G at (0,0) and (1,1) -> row0 green offset = 0
    // BGGR(3): G at (1,0) and (0,1) -> row0 green offset = 1
    const int32_t gOffEvenRow = (bayerPhase == NBR_BAYER_GRBG || bayerPhase == NBR_BAYER_GBRG) ? 0 : 1;

    // Strided scan across 2x2 Bayer macro-blocks (step 4px -> ~12MP takes ~2ms!)
    const int32_t step = 4;
    const int32_t margin = 8;
    const float cx = static_cast<float>(width) * 0.5f;
    const float cy = static_cast<float>(height) * 0.5f;
    const float invRx = 1.0f / std::max(1.0f, cx);
    const float invRy = 1.0f / std::max(1.0f, cy);

    double weightedGradSum = 0.0;
    double weightSum = 0.0;
    int64_t totalSamples = 0;

    // 1024-bin raw histogram (bin = val >> 6) + exact min/max + LSB zero ratios for MSB bit-alignment detection
    uint32_t hist[1024] = {};
    uint32_t rawMin = 65535u;
    uint32_t rawMax = 0u;
    int64_t low2ZeroCount = 0;
    int64_t low4ZeroCount = 0;
    int64_t histTotal = 0;

    for (int32_t y = margin; y < height - margin; y += step) {
        const int32_t yEven = y & ~1;
        const float ny = (static_cast<float>(yEven) - cy) * invRy;
        const float wy = std::exp(-0.9f * ny * ny);
        const uint16_t* rowC = rawBase + static_cast<size_t>(yEven) * stride;
        const uint16_t* rowC1 = rawBase + static_cast<size_t>(yEven + 1) * stride;
        const uint16_t* rowU = rawBase + static_cast<size_t>(yEven - 2) * stride;
        const uint16_t* rowD = rawBase + static_cast<size_t>(yEven + 2) * stride;

        for (int32_t x = margin; x < width - margin; x += step) {
            const int32_t xEven = x & ~1;
            const int32_t gx = xEven + gOffEvenRow;

            // Track full 2x2 Bayer cell distribution so R/G/B peaks are all captured
            const uint16_t cell[4] = {
                rowC[xEven], rowC[xEven + 1],
                rowC1[xEven], rowC1[xEven + 1]
            };
            for (int k = 0; k < 4; ++k) {
                uint32_t v = cell[k];
                if (v < rawMin) rawMin = v;
                if (v > rawMax) rawMax = v;
                hist[v >> 6]++;
                if ((v & 0x3u) == 0u) low2ZeroCount++;
                if ((v & 0xFu) == 0u) low4ZeroCount++;
            }
            histTotal += 4;

            const float gL = static_cast<float>(rowC[gx - 2]);
            const float gR = static_cast<float>(rowC[gx + 2]);
            const float gU = static_cast<float>(rowU[gx]);
            const float gD = static_cast<float>(rowD[gx]);

            const float dx = gR - gL;
            const float dy = gD - gU;
            const float grad2 = dx * dx + dy * dy;

            const float nx = (static_cast<float>(gx) - cx) * invRx;
            const float w = wy * std::exp(-0.9f * nx * nx);
            weightedGradSum += static_cast<double>(grad2) * static_cast<double>(w);
            weightSum += static_cast<double>(w);
            totalSamples++;
        }
    }

    if (totalSamples > 0 && histTotal > 0 && weightSum > 1e-9) {
        outStats->rawMin = rawMin;
        outStats->rawMax = rawMax;
        outStats->low2BitsZeroRatio = static_cast<float>(static_cast<double>(low2ZeroCount) / static_cast<double>(histTotal));
        outStats->low4BitsZeroRatio = static_cast<float>(static_cast<double>(low4ZeroCount) / static_cast<double>(histTotal));

        auto percentileFromHist = [&](double q) -> uint32_t {
            int64_t target = std::max<int64_t>(1, static_cast<int64_t>(std::llround(q * static_cast<double>(histTotal))));
            int64_t acc = 0;
            for (uint32_t b = 0; b < 1024; ++b) {
                acc += hist[b];
                if (acc >= target) {
                    uint32_t est = b * 64u + 32u;
                    return std::clamp(est, rawMin, rawMax);
                }
            }
            return rawMax;
        };

        outStats->rawP01 = percentileFromHist(0.01);
        outStats->rawP50 = percentileFromHist(0.50);
        outStats->rawP98 = percentileFromHist(0.98);

        // Auto-align raw distribution before normalizing sharpness, luma, highlightClipRatio & shadowRatio
        NBRRawBitAlignment align{};
        nbr_detect_raw_bit_alignment(outStats, bl, wl, &align);
        const float shiftScale = static_cast<float>(1u << static_cast<uint32_t>(std::clamp(align.rightShift, 0, 6)));
        const float effRange = std::max(16.0f, align.effectiveWhiteLevel - bl);
        const float rawRange = effRange * shiftScale;
        const float invRawRange = 1.0f / std::max(16.0f, rawRange);

        outStats->sharpnessScore = static_cast<float>(
            (weightedGradSum / weightSum) * static_cast<double>(invRawRange * invRawRange) * 10000.0
        );

        // Compute calibrated luma / clip / shadow ratios cleanly from the 1024-bin histogram
        double normSum = 0.0;
        int64_t clipCnt = 0;
        int64_t shadowCnt = 0;
        const float clipThresh = align.effectiveWhiteLevel * 0.985f;
        const float shadowThresh = bl + effRange * 0.03f;
        const float invEffRange = 1.0f / effRange;
        for (uint32_t b = 0; b < 1024; ++b) {
            if (hist[b] == 0) continue;
            float shiftedVal = static_cast<float>(b * 64u + 32u) / shiftScale;
            float normV = std::clamp((shiftedVal - bl) * invEffRange, 0.0f, 1.0f);
            normSum += static_cast<double>(normV) * static_cast<double>(hist[b]);
            if (shiftedVal >= clipThresh) clipCnt += hist[b];
            if (shiftedVal <= shadowThresh) shadowCnt += hist[b];
        }
        outStats->meanNormalizedLuma = static_cast<float>(normSum / static_cast<double>(histTotal));
        outStats->highlightClipRatio = static_cast<float>(static_cast<double>(clipCnt) / static_cast<double>(histTotal));
        outStats->shadowRatio = static_cast<float>(static_cast<double>(shadowCnt) / static_cast<double>(histTotal));
    }
}

extern "C" void nbr_detect_raw_bit_alignment(
    const NBRBayerFrameStats* stats,
    float blackLevelMean,
    float dngWhiteLevel,
    NBRRawBitAlignment* outAlignment
) {
    if (!outAlignment) return;
    const float bl = std::max(0.0f, blackLevelMean);
    const float wl = std::max(bl + 16.0f, dngWhiteLevel > 64.0f ? dngWhiteLevel : 16383.0f);

    outAlignment->rightShift = 0;
    outAlignment->effectiveWhiteLevel = wl;
    outAlignment->linearP50 = 0.18f;
    outAlignment->linearP98 = 0.75f;

    if (!stats || stats->rawMax == 0) return;

    int32_t shift = 0;
    const float rawMaxF = static_cast<float>(stats->rawMax);

    if (rawMaxF > wl * 1.08f) {
        // Primary case: raw uint16 samples exceed DNG WhiteLevel (e.g. 14-bit MSB << 2 or 12-bit MSB << 4!)
        // Pick the smallest even shift (2, 4, or 6) that maps rawMax into [0 .. wl * 1.08].
        static constexpr int32_t kCandidateShifts[3] = { 2, 4, 6 };
        for (int32_t cand : kCandidateShifts) {
            float shiftedMax = static_cast<float>(stats->rawMax >> cand);
            shift = cand;
            if (shiftedMax <= wl * 1.08f) {
                break;
            }
        }
    } else if (bl >= 16.0f && stats->rawMax > 64u) {
        // Dim-scene MSB check: rawMax didn't exceed WhiteLevel yet because scene is very dark,
        // so verify BOTH near-100% zero low bits AND BlackLevel pedestal shifted upward by 16x or 4x.
        const float p01F = static_cast<float>(stats->rawP01);
        if (stats->low4BitsZeroRatio > 0.992f && p01F >= bl * 12.0f) {
            shift = 4;
        } else if (stats->low2BitsZeroRatio > 0.992f && p01F >= bl * 3.2f) {
            shift = 2;
        }
    }

    const float shiftedMax = static_cast<float>(stats->rawMax >> shift);
    const float effWL = std::max(wl, shiftedMax);
    const float denom = std::max(16.0f, effWL - bl);
    const float p50Shifted = static_cast<float>(stats->rawP50 >> shift);
    const float p98Shifted = static_cast<float>(stats->rawP98 >> shift);

    outAlignment->rightShift = shift;
    outAlignment->effectiveWhiteLevel = effWL;
    outAlignment->linearP50 = std::clamp((p50Shifted - bl) / denom, 0.0f, 1.0f);
    outAlignment->linearP98 = std::clamp((p98Shifted - bl) / denom, 0.0f, 1.0f);
}

extern "C" void nbr_compute_color_science(
    const NBRDNGMetadata* meta,
    float capturedISO,
    float wbTempShiftKelvin,
    float wbTintShift,
    float redGain,
    float greenGain,
    float blueGain,
    float noiseAlphaScale,
    float noiseBetaScale,
    NBRColorScienceResult* outColor
) {
    if (!outColor) return;
    std::memset(outColor, 0, sizeof(NBRColorScienceResult));

    // Safe defaults (Apple Wide-like D65 profile if DNG matrices are absent)
    static const Mat3 kFallbackCM1 = {
         0.85, -0.25, -0.08,
        -0.38,  1.22,  0.18,
        -0.06,  0.16,  0.62
    };
    Mat3 cm1 = kFallbackCM1;
    Mat3 cm2 = kFallbackCM1;
    bool hasCM1 = false;
    bool hasCM2 = false;
    bool hasFM1 = false;
    bool hasFM2 = false;
    Mat3 fm1 = mat3Identity();
    Mat3 fm2 = mat3Identity();
    double T1 = 2856.0;
    double T2 = 6504.0;
    Vec3 asShot = { 0.55, 1.0, 0.65 };
    float baseExpEV = 0.0f;

    if (meta && meta->valid) {
        T1 = illuminantKelvin(meta->illuminant1);
        T2 = illuminantKelvin(meta->illuminant2);
        if (meta->hasColorMatrix1) {
            for (int i = 0; i < 9; ++i) cm1[i] = meta->colorMatrix1[i];
            hasCM1 = true;
        }
        if (meta->hasColorMatrix2) {
            for (int i = 0; i < 9; ++i) cm2[i] = meta->colorMatrix2[i];
            hasCM2 = true;
        } else if (hasCM1) {
            cm2 = cm1;
        }
        if (meta->hasForwardMatrix1) {
            for (int i = 0; i < 9; ++i) fm1[i] = meta->forwardMatrix1[i];
            hasFM1 = true;
        }
        if (meta->hasForwardMatrix2) {
            for (int i = 0; i < 9; ++i) fm2[i] = meta->forwardMatrix2[i];
            hasFM2 = true;
        } else if (hasFM1) {
            fm2 = fm1;
        }
        if (meta->hasAsShotNeutral) {
            asShot = {
                std::clamp(static_cast<double>(meta->asShotNeutral[0]), 0.1, 4.0),
                std::clamp(static_cast<double>(meta->asShotNeutral[1]), 0.1, 4.0),
                std::clamp(static_cast<double>(meta->asShotNeutral[2]), 0.1, 4.0)
            };
        }
        baseExpEV = meta->baselineExposure;
    }

    // 1. Solve scene CCT iteratively from AsShotNeutral per Adobe DNG Spec 1.6
    double solvedCCT = 5500.0;
    double solvedX = 0.3127;
    double solvedY = 0.3290;
    for (int iter = 0; iter < 6; ++iter) {
        double g = (hasCM1 && hasCM2) ? miredWeight(solvedCCT, T1, T2) : 0.0;
        Mat3 cmInterp = (hasCM1 && hasCM2) ? lerpMat3(cm1, cm2, g) : cm1;
        Mat3 cmInv{};
        if (!mat3Invert(cmInterp, cmInv)) break;
        Vec3 xyz = mat3MulVec(cmInv, asShot);
        double sum = xyz[0] + xyz[1] + xyz[2];
        if (sum <= 1e-6) break;
        solvedX = std::clamp(xyz[0] / sum, 0.15, 0.65);
        solvedY = std::clamp(xyz[1] / sum, 0.15, 0.65);
        solvedCCT = xyToCCT(solvedX, solvedY);
    }

    // 2. Apply user XML WB Temperature Shift (Kelvin) and Tint Shift (Green <-> Magenta)
    double finalCCT = std::clamp(solvedCCT + static_cast<double>(wbTempShiftKelvin), 2000.0, 14000.0);
    double refX = 0.0, refY = 0.0;
    double dstX = 0.0, dstY = 0.0;
    cctToXY(solvedCCT, refX, refY);
    cctToXY(finalCCT, dstX, dstY);
    // Preserve original tint offset relative to Planckian locus + apply user wbTintShift
    double duvX = solvedX - refX;
    double duvY = solvedY - refY;
    // Perpendicular to daylight locus is roughly (+0.00025, -0.00050) per tint unit (positive = magenta -> shifts white greenish so scene turns warmer magenta)
    double finalX = std::clamp(dstX + duvX - static_cast<double>(wbTintShift) * 0.00035, 0.16, 0.62);
    double finalY = std::clamp(dstY + duvY + static_cast<double>(wbTintShift) * 0.00060, 0.16, 0.62);

    double gFinal = (hasCM1 && hasCM2) ? miredWeight(finalCCT, T1, T2) : 0.0;
    Mat3 cmFinal = (hasCM1 && hasCM2) ? lerpMat3(cm1, cm2, gFinal) : cm1;

    // Target camera neutral for shifted WB
    Vec3 finalWhiteXYZ = xyToXYZ(finalX, finalY);
    Vec3 targetCamNeutral = mat3MulVec(cmFinal, finalWhiteXYZ);
    for (int k = 0; k < 3; ++k) {
        if (!std::isfinite(targetCamNeutral[k]) || targetCamNeutral[k] <= 0.05) {
            targetCamNeutral[k] = asShot[k];
        }
    }

    // White balance multipliers: wb_i = 1 / neutral_i, normalized so min(wb_i) = 1.0
    // (this preserves exact 1.0 saturation threshold across channels for zero-pink highlight reconstruction!)
    Vec3 rawWB = {
        1.0 / targetCamNeutral[0],
        1.0 / targetCamNeutral[1],
        1.0 / targetCamNeutral[2]
    };
    double minWB = std::min({ rawWB[0], rawWB[1], rawWB[2] });
    if (minWB <= 1e-6) minWB = 1.0;
    Vec3 wbNorm = { rawWB[0] / minWB, rawWB[1] / minWB, rawWB[2] / minWB };

    // 3. Build Camera_WB -> Linear Display P3 (D65) 3x3 matrix
    // Standard illuminant whitepoints
    const Vec3 D50_XYZ = { 0.96422, 1.00000, 0.82521 };
    const Vec3 D65_XYZ = { 0.95047, 1.00000, 1.08883 };
    Mat3 camWBToXYZ_D65 = mat3Identity();

    if (hasFM1) {
        // DNG Spec: ForwardMatrix maps WB-scaled camera colors (where neutral = [1,1,1]) directly to XYZ D50!
        Mat3 fmFinal = hasFM2 ? lerpMat3(fm1, fm2, gFinal) : fm1;
        // Account for our wbNorm normalization: sensor * wbNorm = (sensor / targetCamNeutral) * (1 / minWB),
        // so divide by (1 / minWB) = multiply by minWB so a neutral surface [1,1,1] hits D50 cleanly!
        Mat3 d50ToD65 = bradfordAdapt(D50_XYZ, D65_XYZ);
        camWBToXYZ_D65 = mat3Mul(d50ToD65, fmFinal);
        // Normalize row sums so neutral [1,1,1] maps accurately to D65_XYZ!
        Vec3 mappedWhite = mat3MulVec(camWBToXYZ_D65, { 1.0, 1.0, 1.0 });
        double yScale = (mappedWhite[1] > 1e-4) ? (1.0 / mappedWhite[1]) : 1.0;
        for (int i = 0; i < 9; ++i) camWBToXYZ_D65[i] *= yScale;
    } else {
        Mat3 cmInv{};
        if (mat3Invert(cmFinal, cmInv)) {
            // Undo wbNorm to camera space, convert to XYZ at finalWhiteXYZ, adapt to D65!
            Mat3 diagUndoWB = {
                1.0 / wbNorm[0], 0.0, 0.0,
                0.0, 1.0 / wbNorm[1], 0.0,
                0.0, 0.0, 1.0 / wbNorm[2]
            };
            Mat3 adaptToD65 = bradfordAdapt(finalWhiteXYZ, D65_XYZ);
            camWBToXYZ_D65 = mat3Mul(adaptToD65, mat3Mul(cmInv, diagUndoWB));
            Vec3 mappedWhite = mat3MulVec(camWBToXYZ_D65, { 1.0, 1.0, 1.0 });
            double yScale = (mappedWhite[1] > 1e-4) ? (1.0 / mappedWhite[1]) : 1.0;
            for (int i = 0; i < 9; ++i) camWBToXYZ_D65[i] *= yScale;
        }
    }

    Mat3 camToP3 = mat3Mul(xyzD65ToLinearDisplayP3(), camWBToXYZ_D65);

    // Apply XML user RGB balance gains cleanly in Linear Display P3
    Mat3 userGainMat = {
        std::clamp(static_cast<double>(redGain), 0.75, 1.25), 0.0, 0.0,
        0.0, std::clamp(static_cast<double>(greenGain), 0.75, 1.25), 0.0,
        0.0, 0.0, std::clamp(static_cast<double>(blueGain), 0.75, 1.25)
    };
    Mat3 finalP3 = mat3Mul(userGainMat, camToP3);

    for (int k = 0; k < 3; ++k) outColor->wbMultipliers[k] = static_cast<float>(wbNorm[k]);
    for (int i = 0; i < 9; ++i) outColor->camToDisplayP3[i] = static_cast<float>(finalP3[i]);
    outColor->estimatedCCT = static_cast<float>(solvedCCT);
    outColor->finalCCT = static_cast<float>(finalCCT);
    // Conservative clamp on DNG BaselineExposure so aggressive Apple HDR metadata cannot double-blow highlights;
    // DirectRAWMetalEngine further anchors total exposure gain against real frame linear p50/p98 percentiles.
    outColor->exposureGain = static_cast<float>(std::pow(2.0, std::clamp(static_cast<double>(baseExpEV), -1.2, 2.0)));

    // 4. Calibrated Sensor Noise Model (Shot noise S + Read noise O in normalized [0..1] linear space)
    double shotS = 0.0;
    double readO = 0.0;
    if (meta && meta->hasNoiseProfile && (meta->noiseProfileS[1] > 0.0 || meta->noiseProfileO[1] > 0.0)) {
        shotS = std::max(1e-7, (meta->noiseProfileS[0] + meta->noiseProfileS[1] + meta->noiseProfileS[2]) / 3.0);
        readO = std::max(1e-8, (meta->noiseProfileO[0] + meta->noiseProfileO[1] + meta->noiseProfileO[2]) / 3.0);
    } else {
        // Physically grounded smartphone 12MP CMOS fallback model scaled by ISO
        double iso = std::clamp(static_cast<double>(capturedISO > 10.0f ? capturedISO : 100.0f), 25.0, 12800.0);
        double isoRel = iso / 100.0;
        shotS = 2.2e-5 * isoRel;
        readO = 1.6e-6 * isoRel * isoRel;
    }

    outColor->sensorNoiseShot = static_cast<float>(shotS * std::clamp(static_cast<double>(noiseAlphaScale), 0.25, 3.0));
    outColor->sensorNoiseRead = static_cast<float>(readO * std::clamp(static_cast<double>(noiseBetaScale), 0.25, 3.0));
}

extern "C" void nbr_regularize_bayer_motion_field(
    NBRTileMotionVector* tileVectors,
    int32_t numTilesX,
    int32_t numTilesY,
    float ghostStrictness,
    NBRMotionFieldSummary* outSummary
) {
    if (outSummary) std::memset(outSummary, 0, sizeof(NBRMotionFieldSummary));
    if (!tileVectors || numTilesX <= 0 || numTilesY <= 0) return;

    const int32_t total = numTilesX * numTilesY;
    const float strict = std::clamp(ghostStrictness, 0.20f, 2.50f);

    // 1. Collect valid tile coordinates normalized to [-1, 1] for stable Huber-IRLS affine fit
    double ax[3] = { 0.0, 0.0, 0.0 }; // dx(x, y) = ax[0] + ax[1]*nx + ax[2]*ny
    double ay[3] = { 0.0, 0.0, 0.0 }; // dy(x, y) = ay[0] + ay[1]*nx + ay[2]*ny

    const double invW = 2.0 / std::max(1, numTilesX);
    const double invH = 2.0 / std::max(1, numTilesY);

    // Initialize with robust median translation
    std::vector<float> initDx;
    std::vector<float> initDy;
    initDx.reserve(total);
    initDy.reserve(total);
    for (int32_t i = 0; i < total; ++i) {
        if (tileVectors[i].isInvalid == 0 &&
            std::isfinite(tileVectors[i].dx) && std::isfinite(tileVectors[i].dy)) {
            initDx.push_back(tileVectors[i].dx);
            initDy.push_back(tileVectors[i].dy);
        }
    }
    if (initDx.empty()) {
        if (outSummary) {
            outSummary->validTileRatio = 0.0f;
            outSummary->isReliable = 0;
        }
        return;
    }

    auto medianVal = [](std::vector<float>& v) -> float {
        size_t mid = v.size() / 2;
        std::nth_element(v.begin(), v.begin() + mid, v.end());
        return v[mid];
    };
    ax[0] = medianVal(initDx);
    ay[0] = medianVal(initDy);

    // 5-iteration Huber-IRLS affine fit
    const double huberDelta = 1.5;
    for (int iter = 0; iter < 5; ++iter) {
        double H[3][3] = {};
        double bx[3] = {};
        double by[3] = {};

        for (int32_t ty = 0; ty < numTilesY; ++ty) {
            double ny = (static_cast<double>(ty) + 0.5) * invH - 1.0;
            for (int32_t tx = 0; tx < numTilesX; ++tx) {
                const auto& mv = tileVectors[ty * numTilesX + tx];
                if (mv.isInvalid != 0 || !std::isfinite(mv.dx) || !std::isfinite(mv.dy)) continue;

                double nx = (static_cast<double>(tx) + 0.5) * invW - 1.0;
                double predX = ax[0] + ax[1] * nx + ax[2] * ny;
                double predY = ay[0] + ay[1] * nx + ay[2] * ny;
                double rx = static_cast<double>(mv.dx) - predX;
                double ry = static_cast<double>(mv.dy) - predY;
                double err = std::sqrt(rx * rx + ry * ry);
                double w = (err <= huberDelta) ? 1.0 : (huberDelta / std::max(err, 1e-6));

                double basis[3] = { 1.0, nx, ny };
                for (int r = 0; r < 3; ++r) {
                    for (int c = 0; c < 3; ++c) {
                        H[r][c] += w * basis[r] * basis[c];
                    }
                    bx[r] += w * basis[r] * static_cast<double>(mv.dx);
                    by[r] += w * basis[r] * static_cast<double>(mv.dy);
                }
            }
        }
        // Small Tikhonov regularization on linear terms to prevent collapse on sparse scenes
        H[0][0] += 1e-4;
        H[1][1] += 1e-2;
        H[2][2] += 1e-2;

        double nextAx[3]{}, nextAy[3]{};
        if (solve3x3(H, bx, nextAx) && solve3x3(H, by, nextAy)) {
            for (int k = 0; k < 3; ++k) {
                ax[k] = nextAx[k];
                ay[k] = nextAy[k];
            }
        }
    }

    // 2. Repair isolated invalid / extreme outlier tiles with 3x3 median or global affine prediction
    // (Threshold tightens when ghostStrictness is high, preventing corrupted motion vectors from smearing moving objects!)
    std::vector<NBRTileMotionVector> copy(tileVectors, tileVectors + total);
    const float maxDev = 6.5f / std::sqrt(strict);
    int32_t validCount = 0;
    double sadSum = 0.0;

    for (int32_t ty = 0; ty < numTilesY; ++ty) {
        double ny = (static_cast<double>(ty) + 0.5) * invH - 1.0;
        for (int32_t tx = 0; tx < numTilesX; ++tx) {
            const int32_t idx = ty * numTilesX + tx;
            double nx = (static_cast<double>(tx) + 0.5) * invW - 1.0;
            float predX = static_cast<float>(ax[0] + ax[1] * nx + ax[2] * ny);
            float predY = static_cast<float>(ay[0] + ay[1] * nx + ay[2] * ny);

            auto mv = copy[idx];
            bool bad = (mv.isInvalid != 0) || !std::isfinite(mv.dx) || !std::isfinite(mv.dy);
            if (!bad) {
                float d = std::hypot(mv.dx - predX, mv.dy - predY);
                if (d > maxDev) bad = true;
            }

            if (bad) {
                float nDx[9], nDy[9];
                int nCnt = 0;
                for (int dy = -1; dy <= 1; ++dy) {
                    int nyi = std::clamp(ty + dy, 0, numTilesY - 1);
                    for (int dx = -1; dx <= 1; ++dx) {
                        int nxi = std::clamp(tx + dx, 0, numTilesX - 1);
                        const auto& nb = copy[nyi * numTilesX + nxi];
                        if (nb.isInvalid == 0 && std::isfinite(nb.dx) && std::isfinite(nb.dy)) {
                            float nd = std::hypot(nb.dx - predX, nb.dy - predY);
                            if (nd <= maxDev) {
                                nDx[nCnt] = nb.dx;
                                nDy[nCnt] = nb.dy;
                                nCnt++;
                            }
                        }
                    }
                }
                if (nCnt >= 3) {
                    std::sort(nDx, nDx + nCnt);
                    std::sort(nDy, nDy + nCnt);
                    tileVectors[idx].dx = nDx[nCnt / 2];
                    tileVectors[idx].dy = nDy[nCnt / 2];
                    tileVectors[idx].isInvalid = 0;
                } else {
                    tileVectors[idx].dx = predX;
                    tileVectors[idx].dy = predY;
                    tileVectors[idx].isInvalid = 0; // Let frequency-domain Wiener shrink moving objects cleanly!
                }
            } else {
                validCount++;
                sadSum += static_cast<double>(mv.sadError);
            }
        }
    }

    if (outSummary) {
        outSummary->validTileRatio = static_cast<float>(validCount) / static_cast<float>(std::max(1, total));
        outSummary->meanSAD = validCount > 0 ? static_cast<float>(sadSum / static_cast<double>(validCount)) : 1.0f;
        outSummary->globalShiftX = static_cast<float>(ax[0]);
        outSummary->globalShiftY = static_cast<float>(ay[0]);
        outSummary->isReliable = (outSummary->validTileRatio >= 0.25f &&
                                  std::hypot(ax[0], ay[0]) < 80.0) ? 1 : 0;
    }
}

extern "C" void nbr_build_tone_curve_lut256(
    float blackPoint,
    float midtoneGamma,
    float curveShadows,
    float curveDarks,
    float curveMidtones,
    float curveLights,
    float curveHighlights,
    float* outLUT256
) {
    if (!outLUT256) return;

    // 7 control knots: endpoints (0, 1) + 5 XML tone curve control points
    constexpr int N = 7;
    const double xs[N] = { 0.0, 0.15, 0.32, 0.50, 0.72, 0.90, 1.0 };
    double ys[N] = {
        0.0,
        std::clamp(0.15 + static_cast<double>(curveShadows),    0.02, 0.45),
        std::clamp(0.32 + static_cast<double>(curveDarks),      0.06, 0.65),
        std::clamp(0.50 + static_cast<double>(curveMidtones),   0.15, 0.85),
        std::clamp(0.72 + static_cast<double>(curveLights),     0.35, 0.95),
        std::clamp(0.90 + static_cast<double>(curveHighlights), 0.55, 0.99),
        1.0
    };

    // Enforce strictly non-decreasing knot y-values before Fritsch-Carlson spline
    for (int i = 1; i < N - 1; ++i) {
        ys[i] = std::max(ys[i], ys[i - 1] + 0.005);
        ys[i] = std::min(ys[i], 1.0 - 0.005 * static_cast<double>(N - 1 - i));
    }

    // Fritsch-Carlson monotonic cubic Hermite tangents
    double secant[N - 1];
    for (int i = 0; i < N - 1; ++i) {
        secant[i] = (ys[i + 1] - ys[i]) / (xs[i + 1] - xs[i]);
    }
    double m[N];
    m[0] = secant[0];
    m[N - 1] = secant[N - 2];
    for (int i = 1; i < N - 1; ++i) {
        m[i] = 0.5 * (secant[i - 1] + secant[i]);
    }
    for (int i = 0; i < N - 1; ++i) {
        if (secant[i] <= 1e-9) {
            m[i] = 0.0;
            m[i + 1] = 0.0;
        } else {
            double a = m[i] / secant[i];
            double b = m[i + 1] / secant[i];
            double h = std::hypot(a, b);
            if (h > 3.0) {
                double scale = 3.0 / h;
                m[i] = scale * a * secant[i];
                m[i + 1] = scale * b * secant[i];
            }
        }
    }

    const double bp = std::clamp(static_cast<double>(blackPoint), -0.05, 0.08);
    const double gammaExp = 1.0 / std::clamp(static_cast<double>(midtoneGamma), 0.75, 1.35);

    double prevVal = 0.0;
    for (int idx = 0; idx < 256; ++idx) {
        double x = static_cast<double>(idx) / 255.0;
        // Apply blackPoint anchor & midtoneGamma first
        double xAdj = std::clamp((x - bp) / std::max(0.5, 1.0 - bp), 0.0, 1.0);
        xAdj = std::pow(xAdj, gammaExp);

        // Locate segment
        int seg = 0;
        while (seg < N - 2 && xAdj > xs[seg + 1]) seg++;
        double h = xs[seg + 1] - xs[seg];
        double t = std::clamp((xAdj - xs[seg]) / std::max(1e-9, h), 0.0, 1.0);
        double t2 = t * t;
        double t3 = t2 * t;
        double h00 =  2.0 * t3 - 3.0 * t2 + 1.0;
        double h10 =        t3 - 2.0 * t2 + t;
        double h01 = -2.0 * t3 + 3.0 * t2;
        double h11 =        t3 -       t2;

        double y = h00 * ys[seg] + h10 * h * m[seg] + h01 * ys[seg + 1] + h11 * h * m[seg + 1];
        y = std::clamp(y, prevVal, 1.0);
        prevVal = y;
        outLUT256[idx] = static_cast<float>(y);
    }
    outLUT256[0] = 0.0f;
    outLUT256[255] = 1.0f;
}

extern "C" int32_t nbr_parse_cube_lut(
    const uint8_t* cubeBytes,
    int64_t byteLength,
    int32_t* outCubeSize,
    float* outRGBA32F,
    int64_t outFloatCapacity
) {
    if (!cubeBytes || byteLength <= 0 || !outCubeSize) return 0;
    *outCubeSize = 0;

    int32_t cubeSize = 0;
    float domainMin[3] = { 0.0f, 0.0f, 0.0f };
    float domainMax[3] = { 1.0f, 1.0f, 1.0f };
    std::vector<float> triplets;

    const char* p = reinterpret_cast<const char*>(cubeBytes);
    const char* end = p + byteLength;

    while (p < end) {
        const char* lineStart = p;
        while (p < end && *p != '\n' && *p != '\r') ++p;
        size_t len = static_cast<size_t>(p - lineStart);
        while (p < end && (*p == '\n' || *p == '\r')) ++p;

        // Trim leading whitespace
        size_t s = 0;
        while (s < len && std::isspace(static_cast<unsigned char>(lineStart[s]))) ++s;
        if (s >= len || lineStart[s] == '#') continue;

        std::string line(lineStart + s, len - s);
        if (line.rfind("LUT_3D_SIZE", 0) == 0) {
            int n = std::atoi(line.c_str() + 11);
            if (n >= 2 && n <= 65) {
                cubeSize = n;
                triplets.reserve(static_cast<size_t>(n) * n * n * 3);
            }
            continue;
        }
        if (line.rfind("DOMAIN_MIN", 0) == 0) {
            const char* c = line.c_str() + 10;
            char* e1 = nullptr; char* e2 = nullptr; char* e3 = nullptr;
            float a = std::strtof(c, &e1);
            float b = e1 ? std::strtof(e1, &e2) : 0.0f;
            float d = e2 ? std::strtof(e2, &e3) : 0.0f;
            if (std::isfinite(a) && std::isfinite(b) && std::isfinite(d)) {
                domainMin[0] = a; domainMin[1] = b; domainMin[2] = d;
            }
            continue;
        }
        if (line.rfind("DOMAIN_MAX", 0) == 0) {
            const char* c = line.c_str() + 10;
            char* e1 = nullptr; char* e2 = nullptr; char* e3 = nullptr;
            float a = std::strtof(c, &e1);
            float b = e1 ? std::strtof(e1, &e2) : 1.0f;
            float d = e2 ? std::strtof(e2, &e3) : 1.0f;
            if (std::isfinite(a) && std::isfinite(b) && std::isfinite(d)) {
                domainMax[0] = a; domainMax[1] = b; domainMax[2] = d;
            }
            continue;
        }
        if (std::isalpha(static_cast<unsigned char>(line[0]))) {
            continue; // TITLE or unsupported keyword
        }

        const char* c = line.c_str();
        char* e1 = nullptr; char* e2 = nullptr; char* e3 = nullptr;
        float r = std::strtof(c, &e1);
        if (e1 == c) continue;
        float g = std::strtof(e1, &e2);
        if (e2 == e1) continue;
        float b = std::strtof(e2, &e3);
        if (e3 == e2) continue;

        if (std::isfinite(r) && std::isfinite(g) && std::isfinite(b)) {
            triplets.push_back(r);
            triplets.push_back(g);
            triplets.push_back(b);
        }
    }

    if (cubeSize < 2 || cubeSize > 65) return 0;
    const size_t expectedEntries = static_cast<size_t>(cubeSize) * cubeSize * cubeSize;
    if (triplets.size() < expectedEntries * 3) return 0;

    *outCubeSize = cubeSize;
    if (!outRGBA32F) return 1;

    const int64_t requiredFloats = static_cast<int64_t>(expectedEntries) * 4;
    if (outFloatCapacity < requiredFloats) return 0;

    const float invSpanR = 1.0f / std::max(1e-5f, domainMax[0] - domainMin[0]);
    const float invSpanG = 1.0f / std::max(1e-5f, domainMax[1] - domainMin[1]);
    const float invSpanB = 1.0f / std::max(1e-5f, domainMax[2] - domainMin[2]);

    for (size_t i = 0; i < expectedEntries; ++i) {
        outRGBA32F[i * 4 + 0] = std::clamp((triplets[i * 3 + 0] - domainMin[0]) * invSpanR, 0.0f, 1.0f);
        outRGBA32F[i * 4 + 1] = std::clamp((triplets[i * 3 + 1] - domainMin[1]) * invSpanG, 0.0f, 1.0f);
        outRGBA32F[i * 4 + 2] = std::clamp((triplets[i * 3 + 2] - domainMin[2]) * invSpanB, 0.0f, 1.0f);
        outRGBA32F[i * 4 + 3] = 1.0f;
    }
    return 1;
}
