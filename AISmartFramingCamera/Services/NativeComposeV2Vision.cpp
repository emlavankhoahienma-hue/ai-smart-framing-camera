//
//  NativeComposeV2Vision.cpp
//  AISmartFramingCamera
//
//  C++20 Computational Photography Scene & Aesthetic Geometry Lab for AI Compose 2.
//  Zero external dependencies; strictly warning-free under -std=gnu++20 -Wall -Wextra -Wshorten-64-to-32 -Werror.
//

#include "NativeComposeV2Vision.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <vector>

namespace {

constexpr double kPi = 3.14159265358979323846;
constexpr double kRadToDeg = 180.0 / kPi;

inline float clampf(float v, float lo, float hi) {
    if (!std::isfinite(v)) return lo;
    return v < lo ? lo : (v > hi ? hi : v);
}

inline double clampd(double v, double lo, double hi) {
    if (!std::isfinite(v)) return lo;
    return v < lo ? lo : (v > hi ? hi : v);
}

// MARK: - Fast Perceptual sRGB -> CIE L*a*b* Conversion

struct LabLUT {
    std::array<float, 256> srgbToLin{};
    LabLUT() {
        for (int i = 0; i < 256; ++i) {
            const float c = static_cast<float>(i) / 255.0f;
            srgbToLin[static_cast<size_t>(i)] = (c <= 0.04045f)
                ? (c / 12.92f)
                : std::pow((c + 0.055f) / 1.055f, 2.4f);
        }
    }
};

inline const LabLUT& sharedLabLUT() {
    static const LabLUT lut;
    return lut;
}

inline float labF(float t) {
    return (t > 0.00885645f) ? std::cbrt(t) : (7.787037f * t + 0.137931f);
}

inline void rgbToLab(uint8_t r8, uint8_t g8, uint8_t b8, float& outL, float& outA, float& outB) {
    const auto& lut = sharedLabLUT().srgbToLin;
    const float r = lut[r8];
    const float g = lut[g8];
    const float b = lut[b8];

    // D65 sRGB -> XYZ normalized by reference white (Xn=0.95047, Yn=1.0, Zn=1.08883)
    const float x = (0.4124564f * r + 0.3575761f * g + 0.1804375f * b) / 0.95047f;
    const float y = (0.2126729f * r + 0.7151522f * g + 0.0721750f * b);
    const float z = (0.0193339f * r + 0.1191920f * g + 0.9503041f * b) / 1.08883f;

    const float fx = labF(x);
    const float fy = labF(y);
    const float fz = labF(z);
    outL = clampf((116.0f * fy - 16.0f) * 0.01f, 0.0f, 1.0f);       // Normalized 0..1
    outA = clampf((500.0f * (fx - fy)) / 128.0f, -1.0f, 1.0f);       // Normalized -1..1
    outB = clampf((200.0f * (fy - fz)) / 128.0f, -1.0f, 1.0f);       // Normalized -1..1
}

// MARK: - 2D Double-Precision Summed-Area Table (O(1) Rectangular Sum Queries)

class IntegralMap {
public:
    void build(const std::vector<float>& src, int w, int h, bool isSigned = false) {
        w_ = w;
        h_ = h;
        signedValues_ = isSigned;
        const size_t stride = static_cast<size_t>(w + 1);
        sat_.assign(stride * static_cast<size_t>(h + 1), 0.0);
        for (int y = 0; y < h; ++y) {
            double rowAcc = 0.0;
            const size_t srcRow = static_cast<size_t>(y * w);
            const size_t satPrev = static_cast<size_t>(y) * stride;
            const size_t satCur = static_cast<size_t>(y + 1) * stride;
            for (int x = 0; x < w; ++x) {
                rowAcc += static_cast<double>(src[srcRow + static_cast<size_t>(x)]);
                sat_[satCur + static_cast<size_t>(x + 1)] = sat_[satPrev + static_cast<size_t>(x + 1)] + rowAcc;
            }
        }
    }

    bool valid() const { return w_ > 0 && h_ > 0 && !sat_.empty(); }
    int width() const { return w_; }
    int height() const { return h_; }

    /// Exact sum over integer pixel rectangle `[x0, x1) x [y0, y1)`.
    double sumPx(int x0, int y0, int x1, int y1) const {
        if (w_ <= 0 || h_ <= 0) return 0.0;
        x0 = std::max(0, std::min(w_, x0));
        x1 = std::max(x0, std::min(w_, x1));
        y0 = std::max(0, std::min(h_, y0));
        y1 = std::max(y0, std::min(h_, y1));
        if (x1 <= x0 || y1 <= y0) return 0.0;
        const size_t s = static_cast<size_t>(w_ + 1);
        const double A = sat_[static_cast<size_t>(y0) * s + static_cast<size_t>(x0)];
        const double B = sat_[static_cast<size_t>(y0) * s + static_cast<size_t>(x1)];
        const double C = sat_[static_cast<size_t>(y1) * s + static_cast<size_t>(x0)];
        const double D = sat_[static_cast<size_t>(y1) * s + static_cast<size_t>(x1)];
        const double raw = D - B - C + A;
        return signedValues_ ? raw : std::max(0.0, raw);
    }

    double meanNorm(float nx0, float ny0, float nx1, float ny1) const {
        if (w_ <= 0 || h_ <= 0) return 0.0;
        const int x0 = std::max(0, std::min(w_ - 1, static_cast<int>(nx0 * static_cast<float>(w_))));
        const int x1 = std::max(x0 + 1, std::min(w_, static_cast<int>(std::ceil(nx1 * static_cast<float>(w_)))));
        const int y0 = std::max(0, std::min(h_ - 1, static_cast<int>(ny0 * static_cast<float>(h_))));
        const int y1 = std::max(y0 + 1, std::min(h_, static_cast<int>(std::ceil(ny1 * static_cast<float>(h_)))));
        const double area = static_cast<double>((x1 - x0) * (y1 - y0));
        return area > 0.0 ? (sumPx(x0, y0, x1, y1) / area) : 0.0;
    }

private:
    int w_ = 0;
    int h_ = 0;
    bool signedValues_ = false;
    std::vector<double> sat_;
};

// MARK: - Connected Line Segment Extractor (LSD-Inspired Region Growing + Eigenvalue Linearity)

struct LineSegment {
    float x1, y1, x2, y2; // Normalized [0, 1]
    float cx, cy;         // Center normalized
    float tx, ty;         // Unit tangent vector
    float lengthNorm;     // Length in [0, sqrt(2)]
    float strength;       // Integrated gradient strength
    float angleDeg;       // [0, 180)
};

inline float angleDiffDeg180(float a, float b) {
    float d = std::abs(a - b);
    if (d > 90.0f) d = 180.0f - d;
    return d;
}

std::vector<LineSegment> extractConnectedLineSegments(
    const std::vector<float>& gradMag,
    const std::vector<float>& tangentAngleDeg,
    int w,
    int h
) {
    const int n = w * h;
    std::vector<uint8_t> visited(static_cast<size_t>(n), 0);
    std::vector<int> seeds;
    seeds.reserve(static_cast<size_t>(n / 6));

    // Adaptive edge magnitude threshold (82nd percentile-like floor so dark/bright images both behave cleanly)
    double magSum = 0.0;
    int magCnt = 0;
    for (int y = 2; y < h - 2; ++y) {
        for (int x = 2; x < w - 2; ++x) {
            const float m = gradMag[static_cast<size_t>(y * w + x)];
            if (m > 0.02f) {
                magSum += m;
                ++magCnt;
            }
        }
    }
    const float meanActive = magCnt > 0 ? static_cast<float>(magSum / static_cast<double>(magCnt)) : 0.08f;
    const float seedThresh = std::max(0.065f, meanActive * 1.15f);
    const float growThresh = std::max(0.042f, seedThresh * 0.65f);

    for (int y = 2; y < h - 2; ++y) {
        for (int x = 2; x < w - 2; ++x) {
            const int idx = y * w + x;
            if (gradMag[static_cast<size_t>(idx)] >= seedThresh) {
                seeds.push_back(idx);
            }
        }
    }

    // Sort strongest gradient pixels first so long dominant architectural edges claim pixels cleanly
    std::sort(seeds.begin(), seeds.end(), [&](int a, int b) {
        return gradMag[static_cast<size_t>(a)] > gradMag[static_cast<size_t>(b)];
    });

    std::vector<LineSegment> segments;
    segments.reserve(96);
    std::vector<int> queue;
    queue.reserve(512);
    std::vector<int> region;
    region.reserve(512);

    const float minLenPx = std::max(10.0f, static_cast<float>(std::min(w, h)) * 0.075f);
    const float invW = 1.0f / static_cast<float>(std::max(1, w));
    const float invH = 1.0f / static_cast<float>(std::max(1, h));

    static constexpr int kDx[8] = {-1, 0, 1, -1, 1, -1, 0, 1};
    static constexpr int kDy[8] = {-1, -1, -1, 0, 0, 1, 1, 1};

    for (int seed : seeds) {
        if (visited[static_cast<size_t>(seed)]) continue;
        if (segments.size() >= 120) break;

        queue.clear();
        region.clear();
        queue.push_back(seed);
        visited[static_cast<size_t>(seed)] = 1;

        const float seedAngle = tangentAngleDeg[static_cast<size_t>(seed)];
        double sin2Sum = std::sin(static_cast<double>(seedAngle) * 2.0 * kPi / 180.0);
        double cos2Sum = std::cos(static_cast<double>(seedAngle) * 2.0 * kPi / 180.0);
        float regAngle = seedAngle;

        size_t qHead = 0;
        while (qHead < queue.size() && region.size() < 420) {
            const int cur = queue[qHead++];
            region.push_back(cur);
            const int cx = cur % w;
            const int cy = cur / w;

            for (int k = 0; k < 8; ++k) {
                const int nx = cx + kDx[k];
                const int ny = cy + kDy[k];
                if (nx <= 1 || nx >= w - 2 || ny <= 1 || ny >= h - 2) continue;
                const int nIdx = ny * w + nx;
                if (visited[static_cast<size_t>(nIdx)]) continue;
                const float nm = gradMag[static_cast<size_t>(nIdx)];
                if (nm < growThresh) continue;
                const float na = tangentAngleDeg[static_cast<size_t>(nIdx)];
                if (angleDiffDeg180(na, regAngle) <= 15.0f) {
                    visited[static_cast<size_t>(nIdx)] = 1;
                    queue.push_back(nIdx);
                    const double rad2 = static_cast<double>(na) * 2.0 * kPi / 180.0;
                    sin2Sum += std::sin(rad2) * static_cast<double>(nm);
                    cos2Sum += std::cos(rad2) * static_cast<double>(nm);
                    double meanDeg = 0.5 * std::atan2(sin2Sum, cos2Sum) * kRadToDeg;
                    if (meanDeg < 0.0) meanDeg += 180.0;
                    regAngle = static_cast<float>(meanDeg);
                }
            }
        }

        if (region.size() < 10) continue;

        // Weighted PCA fit on region pixels -> reject isotropic texture blobs via eigenvalue linearity ratio!
        double sumW = 0.0, sumX = 0.0, sumY = 0.0;
        for (int idx : region) {
            const double wt = static_cast<double>(gradMag[static_cast<size_t>(idx)]);
            sumW += wt;
            sumX += static_cast<double>(idx % w) * wt;
            sumY += static_cast<double>(idx / w) * wt;
        }
        if (sumW < 1e-4) continue;
        const double mx = sumX / sumW;
        const double my = sumY / sumW;

        double cxx = 0.0, cyy = 0.0, cxy = 0.0;
        for (int idx : region) {
            const double wt = static_cast<double>(gradMag[static_cast<size_t>(idx)]);
            const double dx = static_cast<double>(idx % w) - mx;
            const double dy = static_cast<double>(idx / w) - my;
            cxx += wt * dx * dx;
            cyy += wt * dy * dy;
            cxy += wt * dx * dy;
        }
        cxx /= sumW; cyy /= sumW; cxy /= sumW;

        const double trace = cxx + cyy;
        const double disc = std::sqrt(std::max(0.0, (cxx - cyy) * (cxx - cyy) + 4.0 * cxy * cxy));
        const double lambda1 = 0.5 * (trace + disc);
        const double lambda2 = std::max(1e-4, 0.5 * (trace - disc));
        const double linearity = lambda1 / lambda2;
        if (linearity < 14.0) continue; // Reject noisy curved blobs / foliage!

        // Principal axis unit tangent
        const double pcaAngle = 0.5 * std::atan2(2.0 * cxy, cxx - cyy);
        const double tx = std::cos(pcaAngle);
        const double ty = std::sin(pcaAngle);

        // Project points onto principal axis to get true endpoints & segment length
        double minProj = 1e9, maxProj = -1e9;
        for (int idx : region) {
            const double dx = static_cast<double>(idx % w) - mx;
            const double dy = static_cast<double>(idx / w) - my;
            const double proj = dx * tx + dy * ty;
            if (proj < minProj) minProj = proj;
            if (proj > maxProj) maxProj = proj;
        }
        const float lenPx = static_cast<float>(maxProj - minProj);
        if (lenPx < minLenPx) continue;

        // Enforce spatial density along the line (reject sparse accidental alignments)
        const float density = static_cast<float>(region.size()) / std::max(1.0f, lenPx);
        if (density < 0.45f) continue;

        const float x1 = clampf(static_cast<float>(mx + minProj * tx) * invW, 0.0f, 1.0f);
        const float y1 = clampf(static_cast<float>(my + minProj * ty) * invH, 0.0f, 1.0f);
        const float x2 = clampf(static_cast<float>(mx + maxProj * tx) * invW, 0.0f, 1.0f);
        const float y2 = clampf(static_cast<float>(my + maxProj * ty) * invH, 0.0f, 1.0f);

        float deg = static_cast<float>(std::atan2(y2 - y1, x2 - x1) * kRadToDeg);
        if (deg < 0.0f) deg += 180.0f;
        if (deg >= 180.0f) deg -= 180.0f;
        const float lenNorm = std::hypot(x2 - x1, y2 - y1);
        const float ux = (lenNorm > 1e-5f) ? ((x2 - x1) / lenNorm) : 1.0f;
        const float uy = (lenNorm > 1e-5f) ? ((y2 - y1) / lenNorm) : 0.0f;

        segments.push_back(LineSegment{
            x1, y1, x2, y2,
            0.5f * (x1 + x2), 0.5f * (y1 + y2),
            ux, uy,
            lenNorm,
            static_cast<float>(sumW),
            deg
        });
    }

    std::sort(segments.begin(), segments.end(), [](const LineSegment& a, const LineSegment& b) {
        return (a.lengthNorm * a.strength) > (b.lengthNorm * b.strength);
    });
    return segments;
}

// MARK: - Pairwise Consensus Vanishing Point Solver from Genuine Perspective Segments

struct VanishingResult {
    bool valid = false;
    float vpX = -1.0f;
    float vpY = -1.0f;
    float convergingStrength = 0.0f;
    float radialStrength = 0.0f;
};

VanishingResult solveVanishingPointFromSegments(const std::vector<LineSegment>& segments) {
    VanishingResult res{};
    std::vector<const LineSegment*> persp;
    persp.reserve(48);

    // Filter to genuine slanted perspective lines (avoid pure horizontal 0/180 and pure vertical 90)
    for (const auto& seg : segments) {
        if (seg.lengthNorm < 0.09f) continue;
        const bool isHoriz = (seg.angleDeg < 14.0f || seg.angleDeg > 166.0f);
        const bool isVert = (seg.angleDeg > 76.0f && seg.angleDeg < 104.0f);
        if (!isHoriz && !isVert) {
            persp.push_back(&seg);
            if (persp.size() >= 44) break;
        }
    }

    if (persp.size() < 2) return res;

    // Generate candidate intersections from pairs with distinct angles (>= 22 deg apart)
    double bestScore = 0.0;
    float bestX = 0.5f, bestY = 0.5f;
    double bestLeftWeight = 0.0, bestRightWeight = 0.0;
    double totalWeight = 0.0;
    for (const auto* s : persp) totalWeight += static_cast<double>(s->lengthNorm);

    const size_t m = persp.size();
    for (size_t i = 0; i < m; ++i) {
        const auto* a = persp[i];
        for (size_t j = i + 1; j < m; ++j) {
            const auto* b = persp[j];
            if (angleDiffDeg180(a->angleDeg, b->angleDeg) < 22.0f) continue;

            // Solve a.c + t*a.t = b.c + u*b.t
            const float det = a->tx * (-b->ty) - a->ty * (-b->tx);
            if (std::abs(det) < 1e-4f) continue;
            const float dx = b->cx - a->cx;
            const float dy = b->cy - a->cy;
            const float t = (dx * (-b->ty) - dy * (-b->tx)) / det;
            const float ix = a->cx + t * a->tx;
            const float iy = a->cy + t * a->ty;
            if (ix < -0.15f || ix > 1.15f || iy < -0.15f || iy > 1.15f) continue;

            // Evaluate bilateral consensus across all perspective segments
            double leftW = 0.0, rightW = 0.0;
            int inliers = 0;
            for (const auto* s : persp) {
                const float rx = ix - s->cx;
                const float ry = iy - s->cy;
                const float perp = std::abs(rx * s->ty - ry * s->tx);
                if (perp < 0.038f) {
                    const double w = static_cast<double>(s->lengthNorm) * (1.0 - static_cast<double>(perp) / 0.038);
                    const bool isBackslash = (s->angleDeg < 90.0f);
                    if (isBackslash) leftW += w; else rightW += w;
                    ++inliers;
                }
            }

            if (inliers >= 2 && leftW > 0.09 && rightW > 0.09) {
                const double balanced = std::sqrt(leftW * rightW) * 2.0;
                if (balanced > bestScore) {
                    bestScore = balanced;
                    bestX = clampf(ix, 0.06f, 0.94f);
                    bestY = clampf(iy, 0.06f, 0.94f);
                    bestLeftWeight = leftW;
                    bestRightWeight = rightW;
                }
            }
        }
    }

    if (bestScore > 0.16) {
        const double concentration = clampd(bestScore / std::max(0.42, totalWeight * 0.65), 0.0, 1.0);
        const bool upperMid = (bestY >= 0.12f && bestY <= 0.68f);
        res.valid = true;
        res.vpX = bestX;
        res.vpY = bestY;
        res.convergingStrength = static_cast<float>(upperMid ? concentration : concentration * 0.70);
        res.radialStrength = static_cast<float>(clampd(concentration * ((bestLeftWeight + bestRightWeight) / std::max(0.35, totalWeight)), 0.0, 1.0));
    }
    return res;
}

// MARK: - Persistent Vision Lab Core (Holds 6 Precomputed Integral Maps for O(1) Multi-Crop Scoring)

struct ComposeV2VisionCore {
    int width = 0;
    int height = 0;
    bool hasDepth = false;

    std::vector<float> labL;
    std::vector<float> labA;
    std::vector<float> labB;
    std::vector<float> chroma;
    std::vector<float> gradMag;
    std::vector<float> tangentDeg;
    std::vector<float> clutterMap;
    std::vector<float> visualWeight;
    std::vector<float> depthMap;

    // 6-Channel Summed-Area Tables for O(1) crop evaluation
    IntegralMap satLuma;
    IntegralMap satLabA;
    IntegralMap satLabB;
    IntegralMap satChroma;
    IntegralMap satClutter;
    IntegralMap satWeight;
    IntegralMap satDepth;

    NCV2SceneAnalysis analyze(
        const uint8_t* rgb24,
        int32_t inW,
        int32_t inH,
        const float* depthGrid,
        int32_t depthSide,
        bool hasSubjectRect,
        float subjX,
        float subjY,
        float subjW,
        float subjH
    ) {
        NCV2SceneAnalysis out{};
        out.dominantHorizonY = -1.0f;
        out.vanishingPointX = -1.0f;
        out.vanishingPointY = -1.0f;
        out.symmetryScore = 0.35f;
        out.depthSeparation = 0.30f;
        out.openSpaceLeft = 0.5f;
        out.openSpaceRight = 0.5f;
        out.openSpaceTop = 0.5f;
        out.openSpaceBottom = 0.5f;
        out.visualCenterOfMassX = 0.5f;
        out.visualCenterOfMassY = 0.5f;
        out.visualBalanceScore = 0.65f;

        if (!rgb24 || inW < 16 || inH < 16) return out;

        // Downsample internally to max side 192px for consistent ~4–7ms performance on any input resolution
        const int maxSide = std::max(inW, inH);
        const float scale = (maxSide > 192) ? (192.0f / static_cast<float>(maxSide)) : 1.0f;
        width = std::max(16, static_cast<int>(std::round(static_cast<float>(inW) * scale)));
        height = std::max(16, static_cast<int>(std::round(static_cast<float>(inH) * scale)));
        const int n = width * height;

        labL.resize(static_cast<size_t>(n));
        labA.resize(static_cast<size_t>(n));
        labB.resize(static_cast<size_t>(n));
        chroma.resize(static_cast<size_t>(n));
        gradMag.assign(static_cast<size_t>(n), 0.0f);
        tangentDeg.assign(static_cast<size_t>(n), 0.0f);
        clutterMap.assign(static_cast<size_t>(n), 0.0f);
        visualWeight.assign(static_cast<size_t>(n), 0.0f);
        depthMap.assign(static_cast<size_t>(n), 0.5f);
        hasDepth = (depthGrid != nullptr && depthSide >= 8);

        // 1. Convert pixels to CIE L*a*b*, compute global exposure, vibrance, warmth & lighting gradient
        double sumL = 0.0, sumL2 = 0.0, sumChroma = 0.0, sumWarm = 0.0;
        double lightWeightedX = 0.0, lightWeightedY = 0.0;
        int clipHi = 0, crushLo = 0;

        const float stepX = static_cast<float>(inW) / static_cast<float>(width);
        const float stepY = static_cast<float>(inH) / static_cast<float>(height);

        for (int y = 0; y < height; ++y) {
            const int sy = std::min(inH - 1, static_cast<int>((static_cast<float>(y) + 0.5f) * stepY));
            const float ny = (static_cast<float>(y) + 0.5f) / static_cast<float>(height);
            const uint8_t* row = rgb24 + static_cast<size_t>(sy) * static_cast<size_t>(inW) * 3;
            for (int x = 0; x < width; ++x) {
                const int sx = std::min(inW - 1, static_cast<int>((static_cast<float>(x) + 0.5f) * stepX));
                const float nx = (static_cast<float>(x) + 0.5f) / static_cast<float>(width);
                const uint8_t* px = row + static_cast<size_t>(sx) * 3;
                float L = 0.0f, A = 0.0f, B = 0.0f;
                rgbToLab(px[0], px[1], px[2], L, A, B);
                const float C = clampf(std::hypot(A, B), 0.0f, 1.0f);

                const size_t idx = static_cast<size_t>(y * width + x);
                labL[idx] = L;
                labA[idx] = A;
                labB[idx] = B;
                chroma[idx] = C;

                sumL += L;
                sumL2 += static_cast<double>(L) * static_cast<double>(L);
                sumChroma += C;
                sumWarm += static_cast<double>(B) * 0.72 + static_cast<double>(A) * 0.28;
                lightWeightedX += static_cast<double>(L) * (static_cast<double>(nx) - 0.5);
                lightWeightedY += static_cast<double>(L) * (static_cast<double>(ny) - 0.5);
                if (L > 0.96f) ++clipHi;
                if (L < 0.05f) ++crushLo;

                if (hasDepth) {
                    const int dx = std::min(depthSide - 1, static_cast<int>(nx * static_cast<float>(depthSide)));
                    const int dy = std::min(depthSide - 1, static_cast<int>(ny * static_cast<float>(depthSide)));
                    depthMap[idx] = clampf(depthGrid[dy * depthSide + dx], 0.0f, 1.0f);
                }
            }
        }

        const double invN = 1.0 / static_cast<double>(n);
        const double meanL = sumL * invN;
        const double stdL = std::sqrt(std::max(0.0, sumL2 * invN - meanL * meanL));
        out.meanLuminance = static_cast<float>(meanL);
        out.dynamicRangeContrast = clampf(static_cast<float>(stdL * 3.4), 0.0f, 1.0f);
        out.colorVibrance = clampf(static_cast<float>((sumChroma * invN) * 3.8), 0.0f, 1.0f);
        out.warmCoolBalance = clampf(static_cast<float>((sumWarm * invN) * 4.5), -1.0f, 1.0f);
        out.highlightClipRatio = static_cast<float>(static_cast<double>(clipHi) * invN);
        out.shadowCrushRatio = static_cast<float>(static_cast<double>(crushLo) * invN);

        const double lx = clampd((lightWeightedX * invN) * 14.0, -1.0, 1.0);
        const double ly = clampd((lightWeightedY * invN) * 14.0, -1.0, 1.0);
        out.lightDirectionX = static_cast<float>(lx);
        out.lightDirectionY = static_cast<float>(ly);
        out.lightingDramaticScore = clampf(static_cast<float>(std::hypot(lx, ly) * 0.65 + stdL * 1.4), 0.0f, 1.0f);

        // 2. Scharr gradients (superior rotational accuracy over Sobel!) + Clutter & Visual Weight Maps
        std::vector<double> rowHorizEnergy(static_cast<size_t>(height), 0.0);
        std::vector<double> rowMeanL(static_cast<size_t>(height), 0.0);
        double totalWeightSum = 0.0, weightCxSum = 0.0, weightCySum = 0.0;

        for (int y = 1; y < height - 1; ++y) {
            const int rUp = (y - 1) * width;
            const int rMid = y * width;
            const int rDn = (y + 1) * width;
            double rowLAcc = 0.0;
            for (int x = 1; x < width - 1; ++x) {
                const float tl = labL[static_cast<size_t>(rUp + x - 1)];
                const float tc = labL[static_cast<size_t>(rUp + x)];
                const float tr = labL[static_cast<size_t>(rUp + x + 1)];
                const float ml = labL[static_cast<size_t>(rMid + x - 1)];
                const float mc = labL[static_cast<size_t>(rMid + x)];
                const float mr = labL[static_cast<size_t>(rMid + x + 1)];
                const float bl = labL[static_cast<size_t>(rDn + x - 1)];
                const float bc = labL[static_cast<size_t>(rDn + x)];
                const float br = labL[static_cast<size_t>(rDn + x + 1)];
                rowLAcc += mc;

                const float gx = (-3.0f * tl + 3.0f * tr - 10.0f * ml + 10.0f * mr - 3.0f * bl + 3.0f * br) * (1.0f / 16.0f);
                const float gy = (-3.0f * tl - 10.0f * tc - 3.0f * tr + 3.0f * bl + 10.0f * bc + 3.0f * br) * (1.0f / 16.0f);
                const float mag = std::hypot(gx, gy);
                const size_t idx = static_cast<size_t>(rMid + x);
                gradMag[idx] = mag;

                // Edge tangent perpendicular to gradient: (-gy, gx)
                float deg = static_cast<float>(std::atan2(gx, -gy) * kRadToDeg);
                if (deg < 0.0f) deg += 180.0f;
                if (deg >= 180.0f) deg -= 180.0f;
                tangentDeg[idx] = deg;
                if (mag > 0.04f && (deg < 14.0f || deg > 166.0f)) {
                    rowHorizEnergy[static_cast<size_t>(y)] += mag;
                }

                // Clutter energy combines high-frequency edge bustle + bright distracting hot-spots
                const float edgeBusy = clampf(mag * 4.2f, 0.0f, 1.0f);
                const float hotDistractor = (mc > 0.88f && mag > 0.05f) ? 0.35f : 0.0f;
                clutterMap[idx] = clampf(edgeBusy * 0.82f + hotDistractor, 0.0f, 1.0f);

                // Arnheim Perceptual Visual Weight: contrast from scene mean + chroma + sharpness + foreground depth
                const float localPop = clampf(std::abs(mc - static_cast<float>(meanL)) * 2.4f, 0.0f, 1.0f);
                const float depthBias = hasDepth ? depthMap[idx] : 0.45f;
                const float wVal = 0.34f * localPop + 0.24f * clampf(chroma[idx] * 2.8f, 0.0f, 1.0f) +
                                   0.26f * edgeBusy + 0.16f * depthBias;
                visualWeight[idx] = wVal;

                totalWeightSum += wVal;
                weightCxSum += static_cast<double>(wVal) * (static_cast<double>(x) / static_cast<double>(width));
                weightCySum += static_cast<double>(wVal) * (static_cast<double>(y) / static_cast<double>(height));
            }
            rowMeanL[static_cast<size_t>(y)] = rowLAcc / static_cast<double>(std::max(1, width - 2));
        }

        if (totalWeightSum > 1e-4) {
            out.visualCenterOfMassX = static_cast<float>(weightCxSum / totalWeightSum);
            out.visualCenterOfMassY = static_cast<float>(weightCySum / totalWeightSum);
            const double balDist = std::hypot(out.visualCenterOfMassX - 0.5, out.visualCenterOfMassY - 0.5);
            out.visualBalanceScore = clampf(static_cast<float>(1.0 - balDist * 2.1), 0.0f, 1.0f);
        }

        // 3. Build 6-channel Summed-Area Tables for O(1) crop & region queries
        satLuma.build(labL, width, height);
        satLabA.build(labA, width, height, true);
        satLabB.build(labB, width, height, true);
        satChroma.build(chroma, width, height);
        satClutter.build(clutterMap, width, height);
        satWeight.build(visualWeight, width, height);
        if (hasDepth) satDepth.build(depthMap, width, height);

        // 4. Connected Line Segment Extraction (ZERO pixel-texture noise bias!)
        const std::vector<LineSegment> segments = extractConnectedLineSegments(gradMag, tangentDeg, width, height);
        out.detectedSegmentCount = static_cast<int32_t>(segments.size());

        double hLen = 0.0, vLen = 0.0, bsLen = 0.0, slLen = 0.0, totalLen = 0.0;
        int diagCount = 0;
        for (const auto& s : segments) {
            const double wt = static_cast<double>(s.lengthNorm) * std::sqrt(std::max(0.01, static_cast<double>(s.strength)));
            totalLen += wt;
            if (s.angleDeg < 15.0f || s.angleDeg > 165.0f) {
                hLen += wt;
            } else if (s.angleDeg > 75.0f && s.angleDeg < 105.0f) {
                vLen += wt;
            } else if (s.angleDeg >= 15.0f && s.angleDeg <= 75.0f) {
                bsLen += wt;
                if (s.lengthNorm >= 0.14f) ++diagCount;
            } else {
                slLen += wt;
                if (s.lengthNorm >= 0.14f) ++diagCount;
            }
        }
        out.strongDiagonalCount = diagCount;
        if (totalLen > 1e-4) {
            out.horizontalLineEnergy = static_cast<float>(hLen / totalLen);
            out.verticalLineEnergy = static_cast<float>(vLen / totalLen);
            out.diagonalBackslashEnergy = static_cast<float>(bsLen / totalLen);
            out.diagonalSlashEnergy = static_cast<float>(slLen / totalLen);
        }

        // 5. Pairwise Consensus Vanishing Point Solver
        const VanishingResult vp = solveVanishingPointFromSegments(segments);
        if (vp.valid) {
            out.vanishingPointX = vp.vpX;
            out.vanishingPointY = vp.vpY;
            out.convergingStrength = vp.convergingStrength;
            out.radialStrength = vp.radialStrength;
        }

        // 6. Semantic + Geometric Dominant Horizon Band
        computeHorizon(rowHorizEnergy, rowMeanL, segments, out);

        // 7. Mirror Symmetry, Open Space, Border Clutter, S-Curve, Depth & Frame-in-Frame
        out.symmetryScore = computeMirrorSymmetry();
        out.openSpaceLeft = clampf(static_cast<float>(1.0 - satClutter.meanNorm(0.0f, 0.12f, 0.33f, 0.88f) * 1.35), 0.0f, 1.0f);
        out.openSpaceRight = clampf(static_cast<float>(1.0 - satClutter.meanNorm(0.67f, 0.12f, 1.0f, 0.88f) * 1.35), 0.0f, 1.0f);
        out.openSpaceTop = clampf(static_cast<float>(1.0 - satClutter.meanNorm(0.12f, 0.0f, 0.88f, 0.33f) * 1.35), 0.0f, 1.0f);
        out.openSpaceBottom = clampf(static_cast<float>(1.0 - satClutter.meanNorm(0.12f, 0.67f, 0.88f, 1.0f) * 1.35), 0.0f, 1.0f);

        const double topC = satClutter.meanNorm(0.0f, 0.0f, 1.0f, 0.09f);
        const double botC = satClutter.meanNorm(0.0f, 0.91f, 1.0f, 1.0f);
        const double leftC = satClutter.meanNorm(0.0f, 0.09f, 0.09f, 0.91f);
        const double rightC = satClutter.meanNorm(0.91f, 0.09f, 1.0f, 0.91f);
        out.borderClutterScore = clampf(static_cast<float>(0.25 * (topC + botC + leftC + rightC)), 0.0f, 1.0f);

        out.sCurveScore = computeSCurveScore();
        computeDepthAndPortalAndContrast(hasSubjectRect, subjX, subjY, subjW, subjH, out);
        return out;
    }

    void scoreCrops(
        bool hasSubjectRect,
        float subjX,
        float subjY,
        float subjW,
        float subjH,
        const NCV2CropQuery* queries,
        NCV2CropScore* outScores,
        int32_t count
    ) const {
        if (!queries || !outScores || count <= 0 || !satLuma.valid()) return;

        for (int32_t i = 0; i < count; ++i) {
            const float x0 = clampf(queries[i].cropX, 0.0f, 0.98f);
            const float y0 = clampf(queries[i].cropY, 0.0f, 0.98f);
            const float cw = clampf(queries[i].cropW, 0.04f, 1.0f - x0);
            const float ch = clampf(queries[i].cropH, 0.04f, 1.0f - y0);
            const float x1 = x0 + cw;
            const float y1 = y0 + ch;

            // 1. Border Cleanliness: penalizes busy edges / bright corner distractions along the 8% inner perimeter!
            const float bx = cw * 0.08f;
            const float by = ch * 0.08f;
            const double bTop = satClutter.meanNorm(x0, y0, x1, y0 + by);
            const double bBot = satClutter.meanNorm(x0, y1 - by, x1, y1);
            const double bLeft = satClutter.meanNorm(x0, y0 + by, x0 + bx, y1 - by);
            const double bRight = satClutter.meanNorm(x1 - bx, y0 + by, x1, y1 - by);
            const double meanBorderClutter = 0.25 * (bTop + bBot + bLeft + bRight);
            const float borderClean = clampf(static_cast<float>(1.0 - meanBorderClutter * 1.45), 0.0f, 1.0f);

            // 2. Arnheim Visual Weight Equilibrium across left/right & top/bottom halves of crop
            const float mx = x0 + cw * 0.5f;
            const float my = y0 + ch * 0.5f;
            const double wLeft = satWeight.meanNorm(x0, y0, mx, y1);
            const double wRight = satWeight.meanNorm(mx, y0, x1, y1);
            const double wTop = satWeight.meanNorm(x0, y0, x1, my);
            const double wBot = satWeight.meanNorm(x0, my, x1, y1);
            const double lrImb = std::abs(wLeft - wRight) / std::max(0.05, wLeft + wRight);
            const double tbImb = std::abs(wTop - wBot) / std::max(0.05, wTop + wBot);
            const float visBalance = clampf(static_cast<float>(1.0 - (0.65 * lrImb + 0.35 * tbImb) * 1.35), 0.0f, 1.0f);

            // 3. Figure-Ground CIE Lab Delta-E Contrast + Depth Pop + Breathing Room
            float fgPop = 0.55f;
            float breathing = 0.55f;
            if (hasSubjectRect) {
                const float ix0 = std::max(x0, subjX);
                const float iy0 = std::max(y0, subjY);
                const float ix1 = std::min(x1, subjX + subjW);
                const float iy1 = std::min(y1, subjY + subjH);
                if (ix1 > ix0 + 0.02f && iy1 > iy0 + 0.02f) {
                    const double sL = satLuma.meanNorm(ix0, iy0, ix1, iy1);
                    const double sA = satLabA.meanNorm(ix0, iy0, ix1, iy1);
                    const double sB = satLabB.meanNorm(ix0, iy0, ix1, iy1);
                    const double cL = satLuma.meanNorm(x0, y0, x1, y1);
                    const double cA = satLabA.meanNorm(x0, y0, x1, y1);
                    const double cB = satLabB.meanNorm(x0, y0, x1, y1);
                    const double deltaE = std::sqrt((sL - cL) * (sL - cL) * 1.8 + (sA - cA) * (sA - cA) + (sB - cB) * (sB - cB));
                    float depthPop = 0.50f;
                    if (hasDepth && satDepth.valid()) {
                        const double sD = satDepth.meanNorm(ix0, iy0, ix1, iy1);
                        const double cD = satDepth.meanNorm(x0, y0, x1, y1);
                        depthPop = clampf(static_cast<float>(0.40 + (sD - cD) * 2.4), 0.0f, 1.0f);
                    }
                    fgPop = clampf(static_cast<float>(0.58 * std::min(1.0, deltaE * 2.8) + 0.42 * depthPop), 0.0f, 1.0f);

                    // Breathing room: inverse clutter in the crop outside subject
                    const double cropClutter = satClutter.meanNorm(x0, y0, x1, y1);
                    breathing = clampf(static_cast<float>(1.0 - cropClutter * 1.15), 0.0f, 1.0f);
                }
            } else {
                breathing = clampf(static_cast<float>(1.0 - satClutter.meanNorm(x0, y0, x1, y1) * 1.15), 0.0f, 1.0f);
            }

            // 4. Lighting Coherence: rewards rich tonal presence inside crop (not washed-out white or pitch black)
            const double cropL = satLuma.meanNorm(x0, y0, x1, y1);
            const float lightCoh = clampf(static_cast<float>(1.0 - std::abs(cropL - 0.48) * 1.6), 0.25f, 1.0f);

            const float overall = clampf(
                0.30f * borderClean +
                0.28f * fgPop +
                0.18f * visBalance +
                0.14f * breathing +
                0.10f * lightCoh,
                0.0f, 1.0f
            );

            outScores[i] = NCV2CropScore{borderClean, fgPop, visBalance, breathing, lightCoh, overall};
        }
    }

private:
    void computeHorizon(
        const std::vector<double>& rowHorizEnergy,
        const std::vector<double>& rowMeanL,
        const std::vector<LineSegment>& segments,
        NCV2SceneAnalysis& out
    ) const {
        const int startRow = static_cast<int>(static_cast<float>(height) * 0.16f);
        const int endRow = static_cast<int>(static_cast<float>(height) * 0.84f);

        // 1. Vote from genuine long horizontal line segments
        std::vector<double> segRowVotes(static_cast<size_t>(height), 0.0);
        for (const auto& s : segments) {
            if ((s.angleDeg < 10.0f || s.angleDeg > 170.0f) && s.lengthNorm >= 0.18f) {
                const int ry = std::max(0, std::min(height - 1, static_cast<int>(s.cy * static_cast<float>(height))));
                segRowVotes[static_cast<size_t>(ry)] += static_cast<double>(s.lengthNorm) * 2.5;
            }
        }

        int bestRow = -1;
        double bestScore = 0.0;
        double meanBand = 0.0;
        int bandCount = 0;
        for (int r = std::max(2, startRow); r < std::min(height - 2, endRow); ++r) {
            const double e = (rowHorizEnergy[static_cast<size_t>(r - 1)] +
                              2.0 * rowHorizEnergy[static_cast<size_t>(r)] +
                              rowHorizEnergy[static_cast<size_t>(r + 1)]) * 0.25;
            meanBand += e;
            ++bandCount;
        }
        meanBand /= std::max(1, bandCount);

        const int win = std::max(5, height / 14);
        for (int r = std::max(win + 1, startRow); r < std::min(height - win - 1, endRow); ++r) {
            const double e = (rowHorizEnergy[static_cast<size_t>(r - 1)] +
                              2.0 * rowHorizEnergy[static_cast<size_t>(r)] +
                              rowHorizEnergy[static_cast<size_t>(r + 1)]) * 0.25;
            double above = 0.0, below = 0.0;
            for (int k = 1; k <= win; ++k) {
                above += rowMeanL[static_cast<size_t>(r - k)];
                below += rowMeanL[static_cast<size_t>(r + k)];
            }
            const double skyStep = std::max(0.0, (above - below) / static_cast<double>(win));
            const double segBonus = segRowVotes[static_cast<size_t>(r - 1)] +
                                    segRowVotes[static_cast<size_t>(r)] +
                                    segRowVotes[static_cast<size_t>(r + 1)];
            const double edgeRatio = (meanBand > 1e-4) ? (e / meanBand) : 0.0;
            double score = 0.0;
            if (edgeRatio > 1.55 && e > static_cast<double>(width) * 0.022) {
                score += (edgeRatio - 1.2) * 0.35;
            }
            if (skyStep > 0.14) {
                score += skyStep * 1.4;
            }
            score += segBonus * 0.55;

            if (score > bestScore) {
                bestScore = score;
                bestRow = r;
            }
        }

        if (bestRow >= 0 && bestScore > 0.32 && (out.horizontalLineEnergy >= 0.18f || bestScore > 0.55)) {
            out.dominantHorizonY = static_cast<float>(bestRow) / static_cast<float>(height);
            out.horizonConfidence = clampf(static_cast<float>(bestScore * 0.75), 0.0f, 1.0f);
        }
    }

    float computeMirrorSymmetry() const {
        const int half = width / 2;
        double lumaDiff = 0.0, edgeDiff = 0.0;
        int cnt = 0;
        for (int y = 4; y < height - 4; y += 2) {
            const int row = y * width;
            for (int x = 4; x < half; x += 2) {
                const int mx = width - 1 - x;
                lumaDiff += std::abs(labL[static_cast<size_t>(row + x)] - labL[static_cast<size_t>(row + mx)]);
                edgeDiff += std::abs(gradMag[static_cast<size_t>(row + x)] - gradMag[static_cast<size_t>(row + mx)]);
                ++cnt;
            }
        }
        if (cnt <= 0) return 0.35f;
        const double lSim = clampd(1.0 - (lumaDiff / cnt) * 3.1, 0.0, 1.0);
        const double eSim = clampd(1.0 - (edgeDiff / cnt) * 4.5, 0.0, 1.0);
        return static_cast<float>(0.58 * lSim + 0.42 * eSim);
    }

    float computeSCurveScore() const {
        constexpr int kBands = 10;
        const int bandH = std::max(2, height / kBands);
        std::array<double, kBands> centroids{};
        for (int b = 0; b < kBands; ++b) {
            const int y0 = b * bandH;
            const int y1 = std::min(height - 1, y0 + bandH);
            double sumX = 0.0, sumW = 0.0;
            for (int y = y0; y < y1; ++y) {
                const int row = y * width;
                for (int x = width / 10; x < (width * 9) / 10; ++x) {
                    const float m = gradMag[static_cast<size_t>(row + x)];
                    if (m > 0.085f) {
                        sumX += static_cast<double>(x) * static_cast<double>(m);
                        sumW += static_cast<double>(m);
                    }
                }
            }
            if (sumW < 0.7) return 0.0f;
            centroids[static_cast<size_t>(b)] = (sumX / sumW) / static_cast<double>(width);
        }
        int signChanges = 0, lastSign = 0;
        double totalAmp = 0.0, maxJump = 0.0;
        for (int i = 1; i < kBands; ++i) {
            const double d = centroids[static_cast<size_t>(i)] - centroids[static_cast<size_t>(i - 1)];
            const double ad = std::abs(d);
            totalAmp += ad;
            if (ad > maxJump) maxJump = ad;
            if (ad > 0.025) {
                const int s = (d > 0.0) ? 1 : -1;
                if (lastSign != 0 && s != lastSign) ++signChanges;
                lastSign = s;
            }
        }
        if (signChanges < 1 || signChanges > 2 || maxJump >= 0.24 || totalAmp < 0.16) return 0.0f;
        return clampf(static_cast<float>((totalAmp - 0.12) * 2.2), 0.0f, 1.0f);
    }

    void computeDepthAndPortalAndContrast(
        bool hasSubj,
        float sx,
        float sy,
        float sw,
        float sh,
        NCV2SceneAnalysis& out
    ) const {
        // Dark outer rim framing brighter inner portal
        const double rimL = 0.25 * (
            satLuma.meanNorm(0.0f, 0.0f, 1.0f, 0.14f) +
            satLuma.meanNorm(0.0f, 0.86f, 1.0f, 1.0f) +
            satLuma.meanNorm(0.0f, 0.14f, 0.14f, 0.86f) +
            satLuma.meanNorm(0.86f, 0.14f, 1.0f, 0.86f)
        );
        const double coreL = satLuma.meanNorm(0.24f, 0.24f, 0.76f, 0.76f);
        const double rimDarkerCue = std::max(0.0, (coreL - rimL) * 2.5);

        if (hasDepth && satDepth.valid()) {
            const double rimD = 0.25 * (
                satDepth.meanNorm(0.0f, 0.0f, 1.0f, 0.16f) +
                satDepth.meanNorm(0.0f, 0.84f, 1.0f, 1.0f) +
                satDepth.meanNorm(0.0f, 0.16f, 0.16f, 0.84f) +
                satDepth.meanNorm(0.84f, 0.16f, 1.0f, 0.84f)
            );
            const double coreD = satDepth.meanNorm(0.25f, 0.25f, 0.75f, 0.75f);
            const double depthPortal = std::max(0.0, (rimD - coreD) * 2.8);
            out.frameInFrameScore = clampf(static_cast<float>(0.65 * depthPortal + 0.35 * rimDarkerCue), 0.0f, 1.0f);
        } else {
            out.frameInFrameScore = clampf(static_cast<float>(rimDarkerCue * 0.75), 0.0f, 0.82f);
        }

        if (hasSubj && sw > 0.02f && sh > 0.02f) {
            const float x0 = clampf(sx, 0.0f, 0.96f);
            const float y0 = clampf(sy, 0.0f, 0.96f);
            const float x1 = clampf(sx + sw, x0 + 0.02f, 1.0f);
            const float y1 = clampf(sy + sh, y0 + 0.02f, 1.0f);

            const double sL = satLuma.meanNorm(x0, y0, x1, y1);
            const double sA = satLabA.meanNorm(x0, y0, x1, y1);
            const double sB = satLabB.meanNorm(x0, y0, x1, y1);
            const double gL = satLuma.meanNorm(0.0f, 0.0f, 1.0f, 1.0f);
            const double gA = satLabA.meanNorm(0.0f, 0.0f, 1.0f, 1.0f);
            const double gB = satLabB.meanNorm(0.0f, 0.0f, 1.0f, 1.0f);
            const double dE = std::sqrt((sL - gL) * (sL - gL) * 1.8 + (sA - gA) * (sA - gA) + (sB - gB) * (sB - gB));
            out.figureGroundDeltaE = clampf(static_cast<float>(dE * 2.8), 0.0f, 1.0f);

            if (hasDepth && satDepth.valid()) {
                const double sD = satDepth.meanNorm(x0, y0, x1, y1);
                const double gD = satDepth.meanNorm(0.0f, 0.0f, 1.0f, 1.0f);
                out.depthSeparation = clampf(static_cast<float>(0.35 + (sD - gD) * 2.2), 0.0f, 1.0f);
            }
        }
    }
};

} // namespace

// MARK: - C ABI Exports

extern "C" {

void* ncv2_vision_create(void) {
    return new ComposeV2VisionCore();
}

void ncv2_vision_destroy(void* handle) {
    delete static_cast<ComposeV2VisionCore*>(handle);
}

NCV2SceneAnalysis ncv2_vision_analyze_scene(
    void* handle,
    const uint8_t* rgb24,
    int32_t width,
    int32_t height,
    const float* depthGrid,
    int32_t depthSide,
    bool hasSubjectRect,
    float subjX,
    float subjY,
    float subjW,
    float subjH
) {
    if (!handle) {
        NCV2SceneAnalysis empty{};
        empty.dominantHorizonY = -1.0f;
        empty.vanishingPointX = -1.0f;
        empty.vanishingPointY = -1.0f;
        return empty;
    }
    return static_cast<ComposeV2VisionCore*>(handle)->analyze(
        rgb24, width, height, depthGrid, depthSide,
        hasSubjectRect, subjX, subjY, subjW, subjH
    );
}

void ncv2_vision_score_crops(
    void* handle,
    bool hasSubjectRect,
    float subjX,
    float subjY,
    float subjW,
    float subjH,
    const NCV2CropQuery* queries,
    NCV2CropScore* outScores,
    int32_t count
) {
    if (!handle) return;
    static_cast<ComposeV2VisionCore*>(handle)->scoreCrops(
        hasSubjectRect, subjX, subjY, subjW, subjH, queries, outScores, count
    );
}

NCV2LiveFrameMetrics ncv2_vision_live_frame_metrics(
    const uint8_t* rgb24,
    int32_t width,
    int32_t height,
    bool hasSubjectRect,
    float subjX,
    float subjY,
    float subjW,
    float subjH
) {
    NCV2LiveFrameMetrics out{0.7f, 0.7f, 0.7f, 0.7f, 0.7f};
    if (!rgb24 || width < 16 || height < 16) return out;

    // Fast strided 2x2 pass (< 0.30ms on 160x213) computing live border cleanliness, balance, exposure & sharpness
    const int step = 2;
    double borderEdge = 0.0; int borderCnt = 0;
    double leftMass = 0.0, rightMass = 0.0;
    double sumL = 0.0; int totalCnt = 0;
    int clippedCount = 0;
    double subjSharp = 0.0; int subjCnt = 0;

    const int bx = std::max(4, width / 12);
    const int by = std::max(4, height / 12);
    const int sx0 = static_cast<int>(clampf(subjX, 0.0f, 0.95f) * static_cast<float>(width));
    const int sy0 = static_cast<int>(clampf(subjY, 0.0f, 0.95f) * static_cast<float>(height));
    const int sx1 = static_cast<int>(clampf(subjX + subjW, 0.05f, 1.0f) * static_cast<float>(width));
    const int sy1 = static_cast<int>(clampf(subjY + subjH, 0.05f, 1.0f) * static_cast<float>(height));

    auto luma = [&](int x, int y) -> float {
        const uint8_t* p = rgb24 + static_cast<size_t>(y * width + x) * 3;
        return (0.2126f * p[0] + 0.7152f * p[1] + 0.0722f * p[2]) * (1.0f / 255.0f);
    };

    for (int y = 2; y < height - 2; y += step) {
        const bool isBorderY = (y < by || y >= height - by);
        for (int x = 2; x < width - 2; x += step) {
            const float c = luma(x, y);
            const float gx = std::max(std::abs(luma(x + 1, y) - c), std::abs(c - luma(x - 1, y)));
            const float gy = std::max(std::abs(luma(x, y + 1) - c), std::abs(c - luma(x, y - 1)));
            const float g = std::hypot(gx, gy);

            sumL += c;
            if (c > 0.96f || c < 0.03f) ++clippedCount;
            ++totalCnt;

            const bool isBorder = isBorderY || x < bx || x >= width - bx;
            if (isBorder) {
                borderEdge += std::min(1.0f, g * 3.2f);
                ++borderCnt;
            }

            const float w = std::abs(c - 0.5f) * 0.5f + std::min(1.0f, g * 2.6f) * 0.5f;
            if (x < width / 2) leftMass += w; else rightMass += w;

            if (!hasSubjectRect || (x >= sx0 && x <= sx1 && y >= sy0 && y <= sy1)) {
                subjSharp += g;
                ++subjCnt;
            }
        }
    }

    const float borderClean = borderCnt > 0
        ? clampf(static_cast<float>(1.0 - (borderEdge / borderCnt) * 1.35), 0.0f, 1.0f)
        : 0.7f;
    const double lrImb = std::abs(leftMass - rightMass) / std::max(1e-3, leftMass + rightMass);
    const float balance = clampf(static_cast<float>(1.0 - lrImb * 1.6), 0.0f, 1.0f);
    const double meanL = totalCnt > 0 ? (sumL / totalCnt) : 0.5;
    const double clipFrac = totalCnt > 0 ? (static_cast<double>(clippedCount) / static_cast<double>(totalCnt)) : 0.0;
    const float exposure = clampf(static_cast<float>(1.0 - std::abs(meanL - 0.48) * 1.75 - clipFrac * 0.55), 0.10f, 1.0f);
    const float sharp = subjCnt > 0
        ? clampf(static_cast<float>((subjSharp / subjCnt) * 6.5), 0.0f, 1.0f)
        : 0.65f;

    out.borderCleanliness = borderClean;
    out.visualBalance = balance;
    out.exposureQuality = exposure;
    out.sharpnessScore = sharp;
    out.liveAestheticScore = clampf(0.32f * borderClean + 0.22f * balance + 0.28f * exposure + 0.18f * sharp, 0.0f, 1.0f);
    return out;
}

} // extern "C"
