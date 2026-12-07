//
//  DirectRAWShaders.metal
//  AISmartFramingCamera
//
//  Complete 8-Stage True Bayer RAW Multi-Frame Computational Photography Metal Compute Pipeline:
//    Stage 1: Bayer 10/12/14/16-bit Unpack + Per-Phase Black/White Level + OpcodeList2 GainMap + Hot-Pixel Suppress
//    Stage 2: 3-Level Bayer Green Pyramid + Coarse-to-Fine 16x16 Tile Block Match + 3-Iter Sub-Pixel Lucas-Kanade
//    Stage 3: HDR+ 8x8 Overlapped Raised-Cosine 2D DFT Wiener Tile Merge driven by Real DNG Shot+Read NoiseProfile
//             + Anti-Ghosting Outlier Rejection + Highlight-Recovery Short-Shutter Fusion + Sabre Sub-Pixel Detail
//    Stage 4: 4-Phase Invariant (RGGB/GRBG/GBRG/BGGR) Edge-Directed Hamilton-Adams Demosaic
//             + Chroma-Preserving Highlight Reconstruction + Camera Linear RGB -> Linear Display P3 CCM
//    Stage 5: 5-Level Gaussian/Laplacian Pyramid Local Tone Mapping (Mertens-Hasinoff Exposure Fusion)
//    Stage 6: LMC 8.4 Libpatcher Pass 1 — Guided LTM Gain + Display P3 OETF + Split YCbCr Chroma/Luma Bilateral Denoise
//    Stage 7: LMC 8.4 Libpatcher Pass 2 — 3-Scale Frequency Sharpening (Fine/Med/Micro) with Soft Coring & Halo Clamp
//             + 256-Entry Monotonic Tone Curve + Saturation/Vibrance + Optional 3D .cube LUT
//

#include <metal_stdlib>
using namespace metal;

// MARK: - Shared C/Swift/MSL Bit-Identical Uniform Structs

struct DRUnpackUniforms {
    uint fullWidth;
    uint fullHeight;
    uint halfWidth;
    uint halfHeight;
    int  bayerPhase;         // 0=RGGB, 1=GRBG, 2=GBRG, 3=BGGR
    uint hasGainMap;         // 1 if gainMapTex carries OpcodeList2 lens shading
    float whiteLevel;        // Effective WhiteLevel aligned to shifted raw range
    float exposureRatio;     // refExpISO / thisExpISO (1.0 for normal, >1.0 for short highlight frame)
    float4 blackLevel;       // (c00, c10, c01, c11) per 2x2 Bayer cell
    uint rawRightShift;      // 0, 2, 4, or 6 bits right-shift to undo CoreVideo MSB packing
    uint pad0;
    uint pad1;
    uint pad2;
};

struct DRPyramidUniforms {
    uint srcWidth;
    uint srcHeight;
    uint dstWidth;
    uint dstHeight;
};

struct DRTileMotionVector {
    float dx;
    float dy;
    float sadError;
    uint  isInvalid;
};

struct DRAlignUniforms {
    uint imageWidth;
    uint imageHeight;
    uint tileWidth;          // 16 CFA px (= 32 full-res px)
    uint tileHeight;
    uint numTilesX;
    uint numTilesY;
    int  searchRadius;       // +-4 CFA px per pyramid level
    float scaleFactor;       // 2.0 from coarse level, 0.0 at top level
    float exposureRatio;     // photometric alignment normalization
    float pad0;
};

struct DRDFTMergeUniforms {
    uint halfWidth;
    uint halfHeight;
    uint tileGridW;          // number of 8x8 tiles horizontally for this offset pass
    uint tileGridH;
    int  offsetX;            // 0 or 4 (50% overlapped raised-cosine grid -> zero tile seams!)
    int  offsetY;            // 0 or 4
    uint alignNumTilesX;
    uint alignNumTilesY;
    uint alignTileSize;      // 16
    uint frameIndex;         // 1..N-1
    uint totalFrames;
    uint isHighlightFrame;   // 1 if short-shutter highlight recovery frame
    float sensorNoiseShot;   // calibrated linear Shot noise slope S (scaled by XML alpha)
    float sensorNoiseRead;   // calibrated linear Read noise variance O (scaled by XML beta)
    float temporalStrength;  // XML temporalMergeStrength
    float ghostStrictness;   // XML ghostRejectionStrictness
    float sabreStrength;     // XML sabreDetailAccumulation
    float exposureRatio;     // >1.0 for highlight recovery frame
    float spatialPreDenoise; // XML spatialPreMergeDenoise (0 = pure temporal)
    float pad0;
};

struct DRNormalizeMergeUniforms {
    uint halfWidth;
    uint halfHeight;
    uint mergedFrameCount;   // total frames accumulated (including reference frame 0)
    float spatialPreDenoise;
    float sensorNoiseShot;
    float sensorNoiseRead;
    float sabreStrength;
    float pad0;
};

struct DRDemosaicColorUniforms {
    uint fullWidth;
    uint fullHeight;
    uint halfWidth;
    uint halfHeight;
    int  bayerPhase;         // 0=RGGB, 1=GRBG, 2=GBRG, 3=BGGR
    float exposureGain;      // DNG baselineExposure + EV restore
    float sabreDetailBoost;  // subtle sub-pixel detail injection
    float highlightCompress; // pre-matrix highlight shoulder guide
    float4 wbMultipliers;    // (wbR, wbG, wbB, 1.0) normalized so min == 1.0
    float4 camToP3Row0;
    float4 camToP3Row1;
    float4 camToP3Row2;
};

struct DRLTMExposureUniforms {
    uint width;
    uint height;
    float shadowLift;          // XML tone.shadowLift (0..1.5)
    float highlightCompress;   // XML tone.highlightCompression (0..1.5)
    float localContrast;       // XML tone.localContrast (0..1.5)
    float pad0;
    float pad1;
    float pad2;
};

struct DRLTMFuseLevelUniforms {
    uint width;
    uint height;
    uint levelIndex;
    float localContrastBoost;
};

struct DRSplitDenoiseUniforms {
    uint fullWidth;
    uint fullHeight;
    uint halfWidth;
    uint halfHeight;
    float chromaStrength;      // XML denoise.chromaDenoiseStrength (0..1.5)
    float chromaRadius;        // XML denoise.chromaDenoiseRadius (1..4)
    float lumaStrength;        // XML denoise.lumaDenoiseStrength (0..1.0)
    float lumaEdgePreserve;    // XML denoise.lumaEdgePreserve (0.2..2.5)
    float preserveFineGrain;   // XML denoise.preserveFineGrain (0..1.0)
    float shadowLift;
    float highlightCompress;
    float pad0;
};

struct DRFinishUniforms {
    uint width;
    uint height;
    float sharpnessFine;       // XML sharpen.sharpnessFine (0..2.0)
    float sharpnessMedium;     // XML sharpen.sharpnessMedium (0..2.0)
    float microContrast;       // XML sharpen.microContrast (0..1.5)
    float noiseThreshold;      // XML sharpen.sharpenNoiseThreshold (0..0.08)
    float haloClampLimit;      // XML sharpen.haloClampLimit (0.005..0.15)
    float saturation;          // XML color.saturation (0.5..1.6)
    float vibrance;            // XML color.vibrance (-0.5..0.8)
    float lutIntensity;        // XML color.lutIntensity (0..1.0)
    uint  hasLUT;              // 1 if 3D LUT texture is bound
    int   exifOrientation;     // 1..8 baked directly on GPU (saves 48.8 MB CPU CGContext copy!)
    uint  outWidth;
    uint  outHeight;
    uint  pad0;
    uint  pad1;
};

// MARK: - Helpers

static inline float drSafeF(float v) {
    return isfinite(v) ? v : 0.0f;
}

static inline float3 drSafeF3(float3 v) {
    return float3(drSafeF(v.x), drSafeF(v.y), drSafeF(v.z));
}

static inline float4 drSafeF4(float4 v) {
    return float4(drSafeF(v.x), drSafeF(v.y), drSafeF(v.z), drSafeF(v.w));
}

// C1-continuous filmic highlight shoulder:
// Exact 1:1 linear for x <= knee (zero midtone muddiness), smoothly approaches 1.0 asymptotically above knee
// so bright skies/lamps NEVER hard-clip into solid #FFFFFF white slabs!
static inline float drFilmicShoulder(float x, float knee) {
    float v = max(0.0f, drSafeF(x));
    float t0 = clamp(knee, 0.25f, 0.85f);
    if (v <= t0) return v;
    float d = v - t0;
    float headroom = 1.0f - t0;
    return t0 + headroom * (d / (d + headroom));
}

static inline float drReadRawShifted(texture2d<uint, access::read> rawTex, int x, int y, uint rightShift) {
    uint rawVal = rawTex.read(uint2(uint(x), uint(y))).r;
    return float(rawVal >> min(rightShift, 6u));
}

static inline float drP3OETF(float x) {
    // Exact IEC 61966-2-1 / Display P3 transfer curve
    float v = clamp(drSafeF(x), 0.0f, 1.0f);
    return (v <= 0.0031308f) ? (12.92f * v) : (1.055f * pow(v, 1.0f / 2.4f) - 0.055f);
}

static inline float drP3EOTF(float x) {
    // Exact inverse Display P3 electro-optical transfer curve (gamma -> linear)
    float v = clamp(drSafeF(x), 0.0f, 1.0f);
    return (v <= 0.04045f) ? (v / 12.92f) : pow((v + 0.055f) / 1.055f, 2.4f);
}

static inline float3 drP3OETF3(float3 rgb) {
    return float3(drP3OETF(rgb.r), drP3OETF(rgb.g), drP3OETF(rgb.b));
}

static inline float3 drRGBToYCbCr(float3 rgb) {
    // Rec.709 / P3 perceptual luma + chroma separation
    float y  = 0.2126f * rgb.r + 0.7152f * rgb.g + 0.0722f * rgb.b;
    float cb = (rgb.b - y) * 0.5389f;
    float cr = (rgb.r - y) * 0.6350f;
    return float3(y, cb, cr);
}

static inline float3 drYCbCrToRGB(float3 ycc) {
    float r = ycc.x + 1.5748f * ycc.z;
    float g = ycc.x - 0.1873f * ycc.y - 0.4681f * ycc.z;
    float b = ycc.x + 1.8556f * ycc.y;
    return float3(r, g, b);
}

static inline int2 drRedSiteOffset(int bayerPhase) {
    // 0=RGGB:(0,0), 1=GRBG:(1,0), 2=GBRG:(0,1), 3=BGGR:(1,1)
    if (bayerPhase == 1) return int2(1, 0);
    if (bayerPhase == 2) return int2(0, 1);
    if (bayerPhase == 3) return int2(1, 1);
    return int2(0, 0);
}

static inline float drReadBayerFromPlanes(texture2d<float, access::read> planes, int x, int y, int fullW, int fullH) {
    int cx = clamp(x, 0, fullW - 1);
    int cy = clamp(y, 0, fullH - 1);
    float4 quad = planes.read(uint2(uint(cx >> 1), uint(cy >> 1)));
    int slot = ((cy & 1) << 1) | (cx & 1);
    if (slot == 0) return quad.x;
    if (slot == 1) return quad.y;
    if (slot == 2) return quad.z;
    return quad.w;
}

// MARK: - Stage 1: Bayer Unpack + Black/White Linearize + OpcodeList2 GainMap + Hot-Pixel Suppress

kernel void drUnpackBayerToPlanesKernel(
    texture2d<uint, access::read>   rawBayerTex [[texture(0)]],
    texture2d<float, access::sample> gainMapTex [[texture(1)]],
    texture2d<float, access::write> outPlanes   [[texture(2)]],
    texture2d<float, access::write> outGreenLuma [[texture(3)]],
    constant DRUnpackUniforms&      u           [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.halfWidth || gid.y >= u.halfHeight) return;

    int x0 = int(gid.x * 2u);
    int y0 = int(gid.y * 2u);
    int x1 = min(x0 + 1, int(u.fullWidth) - 1);
    int y1 = min(y0 + 1, int(u.fullHeight) - 1);

    float4 rawQuad = float4(
        drReadRawShifted(rawBayerTex, x0, y0, u.rawRightShift),
        drReadRawShifted(rawBayerTex, x1, y0, u.rawRightShift),
        drReadRawShifted(rawBayerTex, x0, y1, u.rawRightShift),
        drReadRawShifted(rawBayerTex, x1, y1, u.rawRightShift)
    );

    // Hot/dead impulse pixel check against 4 same-CFA neighbors (+-2px)
    int xL = max(0, x0 - 2);
    int xR = min(int(u.fullWidth) - 2, x0 + 2);
    int yU = max(0, y0 - 2);
    int yD = min(int(u.fullHeight) - 2, y0 + 2);

    float4 nL = float4(
        drReadRawShifted(rawBayerTex, xL,     y0, u.rawRightShift),
        drReadRawShifted(rawBayerTex, xL + 1, y0, u.rawRightShift),
        drReadRawShifted(rawBayerTex, xL,     y1, u.rawRightShift),
        drReadRawShifted(rawBayerTex, xL + 1, y1, u.rawRightShift)
    );
    float4 nR = float4(
        drReadRawShifted(rawBayerTex, xR,     y0, u.rawRightShift),
        drReadRawShifted(rawBayerTex, xR + 1, y0, u.rawRightShift),
        drReadRawShifted(rawBayerTex, xR,     y1, u.rawRightShift),
        drReadRawShifted(rawBayerTex, xR + 1, y1, u.rawRightShift)
    );
    float4 nU = float4(
        drReadRawShifted(rawBayerTex, x0, yU,     u.rawRightShift),
        drReadRawShifted(rawBayerTex, x1, yU,     u.rawRightShift),
        drReadRawShifted(rawBayerTex, x0, yU + 1, u.rawRightShift),
        drReadRawShifted(rawBayerTex, x1, yU + 1, u.rawRightShift)
    );
    float4 nD = float4(
        drReadRawShifted(rawBayerTex, x0, yD,     u.rawRightShift),
        drReadRawShifted(rawBayerTex, x1, yD,     u.rawRightShift),
        drReadRawShifted(rawBayerTex, x0, yD + 1, u.rawRightShift),
        drReadRawShifted(rawBayerTex, x1, yD + 1, u.rawRightShift)
    );

    float4 nMax = max(max(nL, nR), max(nU, nD));
    float4 nMin = min(min(nL, nR), min(nU, nD));
    float4 nAvg = 0.25f * (nL + nR + nU + nD);
    float4 nSpan = max(nMax - nMin, float4(u.whiteLevel * 0.03f));
    bool4 isHot = (rawQuad > nMax + nSpan * 3.5f) && ((rawQuad - nAvg) > u.whiteLevel * 0.14f);
    rawQuad = select(rawQuad, nAvg, isHot);

    // Per-phase black level subtraction & linear normalization into [0..1+]
    float4 denom = max(float4(u.whiteLevel) - u.blackLevel, float4(16.0f));
    float4 linQuad = clamp(drSafeF4((rawQuad - u.blackLevel) / denom), float4(0.0f), float4(4.0f));

    // Apply OpcodeList2 4-phase Lens Shading GainMap if available
    if (u.hasGainMap != 0u) {
        constexpr sampler linSamp(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 uv = (float2(gid) + 0.5f) / float2(float(u.halfWidth), float(u.halfHeight));
        float4 gm = clamp(drSafeF4(gainMapTex.sample(linSamp, uv)), float4(0.5f), float4(4.0f));
        linQuad *= gm;
    }

    outPlanes.write(drSafeF4(linQuad), gid);

    // Extract Bayer green channel average for alignment pyramid (independent of R/B WB!)
    float gLuma = (u.bayerPhase == 1 || u.bayerPhase == 2)
        ? (0.5f * (linQuad.x + linQuad.w))
        : (0.5f * (linQuad.y + linQuad.z));
    // Sqrt-compress linear luma strictly for alignment robustness across shadow & highlight detail
    float alignLuma = sqrt(max(0.0f, gLuma * max(0.1f, u.exposureRatio)));
    outGreenLuma.write(float4(alignLuma, 0.0f, 0.0f, 1.0f), gid);
}

// MARK: - Stage 2: 3-Level Bayer Green Pyramid + Coarse-to-Fine 16x16 Block Matching + Lucas-Kanade

kernel void drDownsampleLuma2x2Kernel(
    texture2d<float, access::sample> inTex  [[texture(0)]],
    texture2d<float, access::write>  outTex [[texture(1)]],
    constant DRPyramidUniforms&      u      [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.dstWidth || gid.y >= u.dstHeight) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(float(u.dstWidth), float(u.dstHeight));
    float2 h = 0.5f / float2(float(u.srcWidth), float(u.srcHeight));
    float4 avg = 0.25f * (
        inTex.sample(s, uv + float2(-h.x, -h.y)) +
        inTex.sample(s, uv + float2( h.x, -h.y)) +
        inTex.sample(s, uv + float2(-h.x,  h.y)) +
        inTex.sample(s, uv + float2( h.x,  h.y))
    );
    outTex.write(avg, gid);
}

kernel void drTileBlockMatchKernel(
    texture2d<float, access::read>  refLuma       [[texture(0)]],
    texture2d<float, access::read>  secLuma       [[texture(1)]],
    constant DRTileMotionVector*    coarseVectors [[buffer(0)]],
    device   DRTileMotionVector*    fineVectors   [[buffer(1)]],
    constant DRAlignUniforms&       u             [[buffer(2)]],
    uint2 tileId [[thread_position_in_grid]]
) {
    if (tileId.x >= u.numTilesX || tileId.y >= u.numTilesY) return;
    uint linearIdx = tileId.y * u.numTilesX + tileId.x;

    float initDx = 0.0f;
    float initDy = 0.0f;
    if (coarseVectors != nullptr && u.scaleFactor > 0.5f) {
        uint cW = max(1u, u.imageWidth / 2u);
        uint cH = max(1u, u.imageHeight / 2u);
        uint cTX = max(1u, (cW + u.tileWidth - 1u) / u.tileWidth);
        uint cTY = max(1u, (cH + u.tileHeight - 1u) / u.tileHeight);
        uint cx = min(tileId.x / 2u, cTX - 1u);
        uint cy = min(tileId.y / 2u, cTY - 1u);
        DRTileMotionVector cv = coarseVectors[cy * cTX + cx];
        if (cv.isInvalid == 0u && isfinite(cv.dx) && isfinite(cv.dy)) {
            initDx = clamp(cv.dx * u.scaleFactor, -48.0f, 48.0f);
            initDy = clamp(cv.dy * u.scaleFactor, -48.0f, 48.0f);
        }
    }

    int baseX = int(round(initDx));
    int baseY = int(round(initDy));
    int startX = int(tileId.x * u.tileWidth);
    int startY = int(tileId.y * u.tileHeight);
    int imgW = int(u.imageWidth);
    int imgH = int(u.imageHeight);
    int radius = u.searchRadius;

    float bestSAD = 1e9f;
    int bestDx = baseX;
    int bestDy = baseY;

    for (int dy = -radius; dy <= radius; ++dy) {
        int candY = baseY + dy;
        for (int dx = -radius; dx <= radius; ++dx) {
            int candX = baseX + dx;
            float sad = 0.0f;
            int cnt = 0;
            for (uint py = 0; py < u.tileHeight; py += 2) {
                int ry = startY + int(py);
                int sy = ry + candY;
                if (ry < 0 || ry >= imgH || sy < 0 || sy >= imgH) continue;
                for (uint px = 0; px < u.tileWidth; px += 2) {
                    int rx = startX + int(px);
                    int sx = rx + candX;
                    if (rx < 0 || rx >= imgW || sx < 0 || sx >= imgW) continue;
                    float rv = refLuma.read(uint2(uint(rx), uint(ry))).r;
                    float sv = secLuma.read(uint2(uint(sx), uint(sy))).r;
                    // Huber-capped L1 residual prevents isolated moving speculars from corrupting alignment
                    sad += min(abs(rv - sv), 0.35f);
                    cnt++;
                }
            }
            if (cnt > 8) {
                float normSAD = sad / float(cnt);
                if (normSAD < bestSAD) {
                    bestSAD = normSAD;
                    bestDx = candX;
                    bestDy = candY;
                }
            }
        }
    }

    DRTileMotionVector outMV;
    outMV.dx = float(bestDx);
    outMV.dy = float(bestDy);
    outMV.sadError = bestSAD;
    outMV.isInvalid = (bestSAD > 0.22f) ? 1u : 0u;
    fineVectors[linearIdx] = outMV;
}

kernel void drSubpixelLKRefineKernel(
    texture2d<float, access::sample> refLuma     [[texture(0)]],
    texture2d<float, access::sample> secLuma     [[texture(1)]],
    device DRTileMotionVector*       tileVectors [[buffer(0)]],
    constant DRAlignUniforms&        u           [[buffer(1)]],
    uint2 tileId [[thread_position_in_grid]]
) {
    if (tileId.x >= u.numTilesX || tileId.y >= u.numTilesY) return;
    uint idx = tileId.y * u.numTilesX + tileId.x;
    DRTileMotionVector mv = tileVectors[idx];
    if (mv.isInvalid != 0u) return;

    constexpr sampler lin(coord::pixel, address::clamp_to_edge, filter::linear);
    float curDx = mv.dx;
    float curDy = mv.dy;
    float startX = float(tileId.x * u.tileWidth);
    float startY = float(tileId.y * u.tileHeight);
    float tW = float(u.tileWidth);
    float tH = float(u.tileHeight);

    for (int iter = 0; iter < 3; ++iter) {
        float sIxx = 0.0f, sIyy = 0.0f, sIxy = 0.0f, sIxt = 0.0f, sIyt = 0.0f;
        for (float py = 1.0f; py < tH - 1.0f; py += 1.0f) {
            float ry = startY + py;
            float sy = ry + curDy;
            for (float px = 1.0f; px < tW - 1.0f; px += 1.0f) {
                float rx = startX + px;
                float sx = rx + curDx;
                float2 rp = float2(rx + 0.5f, ry + 0.5f);
                float2 sp = float2(sx + 0.5f, sy + 0.5f);
                float ix = 0.5f * (refLuma.sample(lin, rp + float2(1.0f, 0.0f)).r - refLuma.sample(lin, rp - float2(1.0f, 0.0f)).r);
                float iy = 0.5f * (refLuma.sample(lin, rp + float2(0.0f, 1.0f)).r - refLuma.sample(lin, rp - float2(0.0f, 1.0f)).r);
                float it = secLuma.sample(lin, sp).r - refLuma.sample(lin, rp).r;
                sIxx += ix * ix;
                sIyy += iy * iy;
                sIxy += ix * iy;
                sIxt += ix * it;
                sIyt += iy * it;
            }
        }
        float lam = max(0.0002f * (sIxx + sIyy), 0.0015f);
        sIxx += lam;
        sIyy += lam;
        float det = sIxx * sIyy - sIxy * sIxy;
        if (abs(det) > 1e-6f) {
            float inv = 1.0f / det;
            float du = clamp(-inv * ( sIyy * sIxt - sIxy * sIyt), -0.9f, 0.9f);
            float dv = clamp(-inv * (-sIxy * sIxt + sIxx * sIyt), -0.9f, 0.9f);
            curDx += du;
            curDy += dv;
            if (abs(du) < 0.015f && abs(dv) < 0.015f) break;
        }
    }

    mv.dx = curDx;
    mv.dy = curDy;
    tileVectors[idx] = mv;
}

// MARK: - Stage 3: HDR+ 8x8 Overlapped Raised-Cosine 2D DFT Wiener Tile Merge (Threadgroup Shared Memory)

// Clear FP32 accumulator buffer with Reference Frame 0 (weight = 1.0)
kernel void drInitMergeAccumulatorKernel(
    texture2d<float, access::read> refPlanes   [[texture(0)]],
    device float4*                 accumBuffer [[buffer(0)]],
    device float*                  sabreAccum  [[buffer(1)]],
    constant DRNormalizeMergeUniforms& u       [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.halfWidth || gid.y >= u.halfHeight) return;
    uint idx = gid.y * u.halfWidth + gid.x;
    accumBuffer[idx] = refPlanes.read(gid);
    sabreAccum[idx] = 0.0f;
}

// Separable 8-point 1D DFT / IDFT helper in threadgroup shared memory (8x8 = 64 threads = 2 Apple SIMD groups!)
static inline float2 drCpxMul(float2 a, float2 b) {
    return float2(a.x * b.x - a.y * b.y, a.x * b.y + a.y * b.x);
}

static inline float drRaisedCosine8(uint i) {
    // w(i) = 0.5 - 0.5 * cos(2*pi*(i + 0.5)/8): exact partition of unity across 4 half-shifted tiles!
    return 0.5f - 0.5f * cos(6.28318530718f * (float(i) + 0.5f) * 0.125f);
}

static inline float2 drSampleMotionBilinear(
    constant DRTileMotionVector* tileVectors,
    float2 cfaPos,
    uint numTilesX,
    uint numTilesY,
    uint tileSize
) {
    float tcX = (cfaPos.x / float(tileSize)) - 0.5f;
    float tcY = (cfaPos.y / float(tileSize)) - 0.5f;
    int tx0 = clamp(int(floor(tcX)), 0, int(numTilesX) - 1);
    int ty0 = clamp(int(floor(tcY)), 0, int(numTilesY) - 1);
    int tx1 = min(tx0 + 1, int(numTilesX) - 1);
    int ty1 = min(ty0 + 1, int(numTilesY) - 1);
    float fx = clamp(tcX - float(tx0), 0.0f, 1.0f);
    float fy = clamp(tcY - float(ty0), 0.0f, 1.0f);

    DRTileMotionVector m00 = tileVectors[uint(ty0) * numTilesX + uint(tx0)];
    DRTileMotionVector m10 = tileVectors[uint(ty0) * numTilesX + uint(tx1)];
    DRTileMotionVector m01 = tileVectors[uint(ty1) * numTilesX + uint(tx0)];
    DRTileMotionVector m11 = tileVectors[uint(ty1) * numTilesX + uint(tx1)];

    float2 d0 = mix(float2(m00.dx, m00.dy), float2(m10.dx, m10.dy), fx);
    float2 d1 = mix(float2(m01.dx, m01.dy), float2(m11.dx, m11.dy), fx);
    return clamp(mix(d0, d1, fy), float2(-48.0f), float2(48.0f));
}

/// Runs ONE shifted 8x8 tile pass (`offsetX, offsetY` in `{0, 4} x {0, 4}`).
/// Dispatched with `threadsPerThreadgroup = (8, 8, 1)` and `threadgroups = (tileGridW, tileGridH, 1)`.
/// Within a single pass, all 8x8 tiles write strictly disjoint coordinates in `accumBuffer` -> ZERO race conditions!
kernel void drDFTWienerMergePassKernel(
    texture2d<float, access::read>   refPlanes   [[texture(0)]],
    texture2d<float, access::sample> altPlanes   [[texture(1)]],
    constant DRTileMotionVector*     tileVectors [[buffer(0)]],
    device   float4*                 accumBuffer [[buffer(1)]],
    device   float*                  sabreAccum  [[buffer(2)]],
    constant DRDFTMergeUniforms&     u           [[buffer(3)]],
    uint2 tgId  [[threadgroup_position_in_grid]],
    uint2 lid   [[thread_position_in_threadgroup]]
) {
    if (tgId.x >= u.tileGridW || tgId.y >= u.tileGridH) return;

    int tileOriginX = int(tgId.x * 8u) + u.offsetX - 4;
    int tileOriginY = int(tgId.y * 8u) + u.offsetY - 4;
    int px = tileOriginX + int(lid.x);
    int py = tileOriginY + int(lid.y);
    int cpx = clamp(px, 0, int(u.halfWidth) - 1);
    int cpy = clamp(py, 0, int(u.halfHeight) - 1);

    float wx = drRaisedCosine8(lid.x);
    float wy = drRaisedCosine8(lid.y);
    float win = wx * wy;

    // 1. Read Reference CFA quad & aligned Alternate CFA quad
    float4 refVal = refPlanes.read(uint2(uint(cpx), uint(cpy)));
    float2 mv = drSampleMotionBilinear(tileVectors, float2(float(cpx), float(cpy)), u.alignNumTilesX, u.alignNumTilesY, u.alignTileSize);

    constexpr sampler linSamp(coord::pixel, address::clamp_to_edge, filter::linear);
    float2 altCoord = float2(float(cpx) + mv.x + 0.5f, float(cpy) + mv.y + 0.5f);
    float4 altRaw = altPlanes.sample(linSamp, altCoord);

    // Normalize exposure for highlight-recovery frames (if ref is clipped near 1.0, let unclipped short frame rescue it!)
    float expScale = max(0.2f, u.exposureRatio);
    float4 altVal = altRaw * expScale;
    bool isShortHDR = (u.isHighlightFrame != 0u && expScale > 1.25f);

    // 2. Shared tile statistics (mean signal + pixel-level ghost residual energy across all 4 CFA channels)
    threadgroup float tgTileMean[64];
    threadgroup float tgTileDiff[64];
    threadgroup float2 tgRefReIm[64];
    threadgroup float2 tgAltReIm[64];
    threadgroup float2 tgTmp0[64];
    threadgroup float2 tgTmp1[64];

    uint lidx = lid.y * 8u + lid.x;
    float meanQuad = 0.25f * (refVal.x + refVal.y + refVal.z + refVal.w);
    float4 absDiff4 = abs(refVal - altVal);
    float maxDiffCh = max(max(absDiff4.x, absDiff4.y), max(absDiff4.z, absDiff4.w));

    tgTileMean[lidx] = meanQuad;
    tgTileDiff[lidx] = maxDiffCh;
    threadgroup_barrier(mem_flags::mem_threadgroup);

    // Parallel reduction inside 64-thread group
    for (uint stride = 32u; stride > 0u; stride >>= 1u) {
        if (lidx < stride) {
            tgTileMean[lidx] += tgTileMean[lidx + stride];
            tgTileDiff[lidx] += tgTileDiff[lidx + stride];
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }

    float tileMean = max(0.0f, tgTileMean[0] * (1.0f / 64.0f));
    float tileMeanDiff = tgTileDiff[0] * (1.0f / 64.0f);

    // Calibrated linear-domain noise variance from DNG NoiseProfile * XML scales
    // Window energy sum(W^2) over 8x8 raised-cosine = (3/8 * 8)^2 = 9.0
    float sigma2Spatial = max(1e-7f, u.sensorNoiseShot * tileMean + u.sensorNoiseRead);
    float sigmaSpatial  = sqrt(sigma2Spatial);
    float sigma2Freq    = 9.0f * sigma2Spatial;

    // Anti-ghosting tile-level coherence gate:
    // If mean L1 diff across the 8x8 tile far exceeds expected noise standard deviation,
    // tighten temporal factor dramatically -> zero double-image ghosting on moving subjects!
    float ghostThresh = (3.4f / max(0.25f, u.ghostStrictness)) * sigmaSpatial + (0.018f / max(0.25f, u.ghostStrictness));
    float tileGhostRatio = tileMeanDiff / max(1e-5f, ghostThresh);
    float tileGhostGuard = exp(-max(0.0f, tileGhostRatio - 0.85f) * (2.6f * u.ghostStrictness));
    float cWiener = u.temporalStrength * 6.0f * tileGhostGuard / max(0.35f, sqrt(u.ghostStrictness));

    // Pixel-level robust pre-clamp for sharp moving boundaries inside a mixed tile (prevents halo ghost around fast hands/cars!)
    float pixGhostTol = max(0.014f, (4.2f / max(0.25f, u.ghostStrictness)) * sigmaSpatial);
    float pixRatio = maxDiffCh / pixGhostTol;
    float pixConfidence = exp(-0.5f * max(0.0f, pixRatio - 1.0f) * max(0.0f, pixRatio - 1.0f) * (2.2f * u.ghostStrictness));
    // Soft-blend altVal toward refVal at moving pixel edges BEFORE DFT so moving edges don't ring inside the 8x8 block!
    float4 altCleaned = mix(refVal, altVal, isShortHDR ? 1.0f : pixConfidence);

    // For short highlight-recovery frames: smoothly inject unclipped highlight detail ONLY where ref approaches saturation
    if (isShortHDR) {
        float4 satMask = smoothstep(float4(0.82f), float4(0.97f), refVal);
        float4 validAlt = clamp(altVal, float4(0.0f), float4(expScale));
        // Only trust short frame where motion is coherent
        float hdrConf = exp(-max(0.0f, tileGhostRatio - 1.4f) * 2.0f);
        altCleaned = mix(refVal, max(refVal, validAlt), satMask * hdrConf);
    }

    // 3. Process all 4 Bayer CFA planes independently through exact 2D 8x8 DFT -> Wiener Shrinkage -> 2D 8x8 IDFT!
    float4 mergedSpatial = float4(0.0f);

    for (int ch = 0; ch < 4; ++ch) {
        float rS = (ch == 0) ? refVal.x : ((ch == 1) ? refVal.y : ((ch == 2) ? refVal.z : refVal.w));
        float aS = (ch == 0) ? altCleaned.x : ((ch == 1) ? altCleaned.y : ((ch == 2) ? altCleaned.z : altCleaned.w));

        tgRefReIm[lidx] = float2(rS * win, 0.0f);
        tgAltReIm[lidx] = float2(aS * win, 0.0f);
        threadgroup_barrier(mem_flags::mem_threadgroup);

        // 1D Horizontal Forward DFT (row = lid.y, freq u = lid.x)
        float2 sumR = float2(0.0f);
        float2 sumA = float2(0.0f);
        for (uint k = 0u; k < 8u; ++k) {
            float angle = -0.78539816339f * float(lid.x * k); // -2*pi*u*k/8
            float2 tw = float2(cos(angle), sin(angle));
            sumR += drCpxMul(tgRefReIm[lid.y * 8u + k], tw);
            sumA += drCpxMul(tgAltReIm[lid.y * 8u + k], tw);
        }
        tgTmp0[lidx] = sumR;
        tgTmp1[lidx] = sumA;
        threadgroup_barrier(mem_flags::mem_threadgroup);

        // 1D Vertical Forward DFT (col = lid.x, freq v = lid.y)
        float2 T0 = float2(0.0f);
        float2 Tk = float2(0.0f);
        for (uint k = 0u; k < 8u; ++k) {
            float angle = -0.78539816339f * float(lid.y * k);
            float2 tw = float2(cos(angle), sin(angle));
            T0 += drCpxMul(tgTmp0[k * 8u + lid.x], tw);
            Tk += drCpxMul(tgTmp1[k * 8u + lid.x], tw);
        }

        // Frequency-Domain Pairwise Wiener Shrinkage (Hasinoff HDR+ Eq. 7):
        //   D = T0 - Tk
        //   A = |D|^2 / (|D|^2 + c * sigma^2_freq)
        //   T_hat = Tk + A * (T0 - Tk)
        float2 D = T0 - Tk;
        float d2 = dot(D, D);
        // Stronger noise averaging at higher frequencies while protecting DC & ultra-low motion cues
        float freqNorm = float(min(lid.x, 8u - lid.x) + min(lid.y, 8u - lid.y)) * 0.125f;
        float freqBoost = 1.0f + 0.65f * freqNorm;
        float wienerA = d2 / max(1e-10f, d2 + cWiener * freqBoost * sigma2Freq);
        float2 That = Tk + wienerA * D;

        // Optional gentle in-DFT spatial high-frequency damping ONLY when XML spatialPreMergeDenoise > 0
        if (u.spatialPreDenoise > 0.001f && (lid.x != 0u || lid.y != 0u)) {
            float mag2 = dot(That, That);
            float spC = u.spatialPreDenoise * 1.4f * freqNorm * sigma2Freq;
            float spKeep = mag2 / max(1e-10f, mag2 + spC);
            That *= spKeep;
        }

        tgRefReIm[lidx] = That;
        threadgroup_barrier(mem_flags::mem_threadgroup);

        // 1D Vertical Inverse DFT
        float2 iCol = float2(0.0f);
        for (uint k = 0u; k < 8u; ++k) {
            float angle = 0.78539816339f * float(lid.y * k);
            float2 tw = float2(cos(angle), sin(angle));
            iCol += drCpxMul(tgRefReIm[k * 8u + lid.x], tw);
        }
        tgTmp0[lidx] = iCol * 0.125f;
        threadgroup_barrier(mem_flags::mem_threadgroup);

        // 1D Horizontal Inverse DFT (real part)
        float outReal = 0.0f;
        for (uint k = 0u; k < 8u; ++k) {
            float angle = 0.78539816339f * float(lid.x * k);
            float2 tw = float2(cos(angle), sin(angle));
            outReal += drCpxMul(tgTmp0[lid.y * 8u + k], tw).x;
        }
        outReal *= 0.125f;

        if (ch == 0) mergedSpatial.x = outReal;
        else if (ch == 1) mergedSpatial.y = outReal;
        else if (ch == 2) mergedSpatial.z = outReal;
        else mergedSpatial.w = outReal;
    }

    // 4. Write overlap-added contribution ONLY for pixels strictly inside image bounds!
    // Remember: `mergedSpatial` already carries the raised-cosine window factor `win`, so summing
    // across the 4 half-shifted passes equals exact 1.0 * merged_frame_k with ZERO seams!
    if (px >= 0 && px < int(u.halfWidth) && py >= 0 && py < int(u.halfHeight)) {
        uint outIdx = uint(py) * u.halfWidth + uint(px);
        accumBuffer[outIdx] += mergedSpatial;

        // Sabre sub-pixel confidence accumulation (rewards sub-pixel shifted static micro-samples!)
        if (u.sabreStrength > 0.001f && !isShortHDR) {
            float2 fracShift = abs(fract(mv) - 0.5f);
            float subpixRichness = 1.0f - min(1.0f, 2.0f * max(fracShift.x, fracShift.y)); // peaks at 0.5px shift
            sabreAccum[outIdx] += win * pixConfidence * tileGhostGuard * (0.35f + 0.65f * subpixRichness);
        }
    }
}

kernel void drNormalizeMergedPlanesKernel(
    device const float4*               accumBuffer     [[buffer(0)]],
    device const float*                sabreAccum      [[buffer(1)]],
    texture2d<float, access::write>    outMergedPlanes [[texture(0)]],
    texture2d<float, access::write>    outSabreConf    [[texture(1)]],
    constant DRNormalizeMergeUniforms& u               [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.halfWidth || gid.y >= u.halfHeight) return;
    uint idx = gid.y * u.halfWidth + gid.x;
    float invN = 1.0f / float(max(1u, u.mergedFrameCount));
    float4 merged = clamp(drSafeF4(accumBuffer[idx] * invN), float4(0.0f), float4(8.0f));
    outMergedPlanes.write(merged, gid);

    float maxAlt = float(max(1u, u.mergedFrameCount - 1u));
    float conf = clamp(sabreAccum[idx] / maxAlt, 0.0f, 1.0f) * u.sabreStrength;
    outSabreConf.write(float4(conf, 0.0f, 0.0f, 1.0f), gid);
}

// MARK: - Stage 4: 4-Phase Invariant Edge-Directed Demosaic + Highlight Recovery + Camera->Linear Display P3 CCM

kernel void drDemosaicAndColorP3Kernel(
    texture2d<float, access::read>  mergedPlanes    [[texture(0)]],
    texture2d<float, access::read>  sabreConfTex    [[texture(1)]],
    texture2d<float, access::write> outLinearP3Full [[texture(2)]],
    constant DRDemosaicColorUniforms& u             [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.fullWidth || gid.y >= u.fullHeight) return;

    int x = int(gid.x);
    int y = int(gid.y);
    int W = int(u.fullWidth);
    int H = int(u.fullHeight);

    // Canonical Red-relative parity (mathematically identical across RGGB/GRBG/GBRG/BGGR!)
    int2 rOff = drRedSiteOffset(u.bayerPhase);
    int relX = (x ^ rOff.x) & 1;
    int relY = (y ^ rOff.y) & 1;

    // Fetch 5x5 local Bayer neighborhood
    float cC  = drReadBayerFromPlanes(mergedPlanes, x,     y,     W, H);
    float cL1 = drReadBayerFromPlanes(mergedPlanes, x - 1, y,     W, H);
    float cR1 = drReadBayerFromPlanes(mergedPlanes, x + 1, y,     W, H);
    float cU1 = drReadBayerFromPlanes(mergedPlanes, x,     y - 1, W, H);
    float cD1 = drReadBayerFromPlanes(mergedPlanes, x,     y + 1, W, H);
    float cL2 = drReadBayerFromPlanes(mergedPlanes, x - 2, y,     W, H);
    float cR2 = drReadBayerFromPlanes(mergedPlanes, x + 2, y,     W, H);
    float cU2 = drReadBayerFromPlanes(mergedPlanes, x,     y - 2, W, H);
    float cD2 = drReadBayerFromPlanes(mergedPlanes, x,     y + 2, W, H);
    float cUL = drReadBayerFromPlanes(mergedPlanes, x - 1, y - 1, W, H);
    float cUR = drReadBayerFromPlanes(mergedPlanes, x + 1, y - 1, W, H);
    float cDL = drReadBayerFromPlanes(mergedPlanes, x - 1, y + 1, W, H);
    float cDR = drReadBayerFromPlanes(mergedPlanes, x + 1, y + 1, W, H);

    float R = 0.0f;
    float G = 0.0f;
    float B = 0.0f;

    if (relX == 0 && relY == 0) {
        // RED site: neighbors L1/R1/U1/D1 are Green; UL/UR/DL/DR are Blue; L2/R2/U2/D2 are Red
        R = cC;
        float dH = abs(cL1 - cR1) + abs(2.0f * cC - cL2 - cR2);
        float dV = abs(cU1 - cD1) + abs(2.0f * cC - cU2 - cD2);
        float wH = (dV * dV + 1e-6f) / (dH * dH + dV * dV + 2e-6f);
        float gH = 0.5f * (cL1 + cR1) + 0.25f * (2.0f * cC - cL2 - cR2);
        float gV = 0.5f * (cU1 + cD1) + 0.25f * (2.0f * cC - cU2 - cD2);
        G = clamp(mix(gV, gH, wH), 0.0f, 4.0f);

        // Residual color-difference diagonal Blue interpolation (kills purple/green edge fringes!)
        float gUL = 0.5f * (cU1 + cL1);
        float gUR = 0.5f * (cU1 + cR1);
        float gDL = 0.5f * (cD1 + cL1);
        float gDR = 0.5f * (cD1 + cR1);
        float dDiag1 = abs(cUL - cDR) + abs(gUL - gDR);
        float dDiag2 = abs(cUR - cDL) + abs(gUR - gDL);
        float wD1 = (dDiag2 * dDiag2 + 1e-6f) / (dDiag1 * dDiag1 + dDiag2 * dDiag2 + 2e-6f);
        float b1 = G + 0.5f * ((cUL - gUL) + (cDR - gDR));
        float b2 = G + 0.5f * ((cUR - gUR) + (cDL - gDL));
        B = max(0.0f, mix(b2, b1, wD1));
    } else if (relX == 1 && relY == 1) {
        // BLUE site: neighbors L1/R1/U1/D1 are Green; UL/UR/DL/DR are Red; L2/R2/U2/D2 are Blue
        B = cC;
        float dH = abs(cL1 - cR1) + abs(2.0f * cC - cL2 - cR2);
        float dV = abs(cU1 - cD1) + abs(2.0f * cC - cU2 - cD2);
        float wH = (dV * dV + 1e-6f) / (dH * dH + dV * dV + 2e-6f);
        float gH = 0.5f * (cL1 + cR1) + 0.25f * (2.0f * cC - cL2 - cR2);
        float gV = 0.5f * (cU1 + cD1) + 0.25f * (2.0f * cC - cU2 - cD2);
        G = clamp(mix(gV, gH, wH), 0.0f, 4.0f);

        float gUL = 0.5f * (cU1 + cL1);
        float gUR = 0.5f * (cU1 + cR1);
        float gDL = 0.5f * (cD1 + cL1);
        float gDR = 0.5f * (cD1 + cR1);
        float dDiag1 = abs(cUL - cDR) + abs(gUL - gDR);
        float dDiag2 = abs(cUR - cDL) + abs(gUR - gDL);
        float wD1 = (dDiag2 * dDiag2 + 1e-6f) / (dDiag1 * dDiag1 + dDiag2 * dDiag2 + 2e-6f);
        float r1 = G + 0.5f * ((cUL - gUL) + (cDR - gDR));
        float r2 = G + 0.5f * ((cUR - gUR) + (cDL - gDL));
        R = max(0.0f, mix(r2, r1, wD1));
    } else if (relX == 1 && relY == 0) {
        // GREEN on RED row: L1/R1 are Red, U1/D1 are Blue; edge-weighted residual color-difference kills zipper fringes!
        G = cC;
        float gAtL = 0.25f * (cC + cL2 + cUL + cDL);
        float gAtR = 0.25f * (cC + cR2 + cUR + cDR);
        float gAtU = 0.25f * (cC + cU2 + cUL + cUR);
        float gAtD = 0.25f * (cC + cD2 + cDL + cDR);
        float wL = 1.0f / (abs(cC - cL2) + abs(gAtL - G) + 0.006f);
        float wR = 1.0f / (abs(cC - cR2) + abs(gAtR - G) + 0.006f);
        float wU = 1.0f / (abs(cC - cU2) + abs(gAtU - G) + 0.006f);
        float wD = 1.0f / (abs(cC - cD2) + abs(gAtD - G) + 0.006f);
        R = max(0.0f, G + ((cL1 - gAtL) * wL + (cR1 - gAtR) * wR) / (wL + wR));
        B = max(0.0f, G + ((cU1 - gAtU) * wU + (cD1 - gAtD) * wD) / (wU + wD));
    } else {
        // GREEN on BLUE row: L1/R1 are Blue, U1/D1 are Red
        G = cC;
        float gAtL = 0.25f * (cC + cL2 + cUL + cDL);
        float gAtR = 0.25f * (cC + cR2 + cUR + cDR);
        float gAtU = 0.25f * (cC + cU2 + cUL + cUR);
        float gAtD = 0.25f * (cC + cD2 + cDL + cDR);
        float wL = 1.0f / (abs(cC - cL2) + abs(gAtL - G) + 0.006f);
        float wR = 1.0f / (abs(cC - cR2) + abs(gAtR - G) + 0.006f);
        float wU = 1.0f / (abs(cC - cU2) + abs(gAtU - G) + 0.006f);
        float wD = 1.0f / (abs(cC - cD2) + abs(gAtD - G) + 0.006f);
        B = max(0.0f, G + ((cL1 - gAtL) * wL + (cR1 - gAtR) * wR) / (wL + wR));
        R = max(0.0f, G + ((cU1 - gAtU) * wU + (cD1 - gAtD) * wD) / (wU + wD));
    }

    // Sabre high-confidence sub-pixel detail enhancement directly on linear green structure (zero halo!)
    float sabreConf = sabreConfTex.read(uint2(gid.x >> 1u, gid.y >> 1u)).r;
    if (sabreConf > 0.01f && u.sabreDetailBoost > 0.001f) {
        float gLap = G - 0.25f * (
            ((relX == relY) ? cL1 : cL2) +
            ((relX == relY) ? cR1 : cR2) +
            ((relX == relY) ? cU1 : cU2) +
            ((relX == relY) ? cD1 : cD2)
        );
        float sabreDelta = clamp(gLap * 0.24f * sabreConf * u.sabreDetailBoost, -0.04f, 0.04f);
        float ratio = (G > 1e-4f) ? clamp((G + sabreDelta) / G, 0.85f, 1.18f) : 1.0f;
        R *= ratio;
        G *= ratio;
        B *= ratio;
    }

    // Apply white balance multipliers (normalized so min == 1.0)
    float3 camRaw = float3(R, G, B);
    float3 camWB = camRaw * u.wbMultipliers.rgb;

    // Stage 4A: True Green-Channel Highlight Inpainting (LibRaw / GCam Highlight Recovery)
    // On iPhone Bayer sensors, Green saturates first (~0.72..0.95) while R & B remain lower;
    // multiplying by wbMultipliers (~[1.9, 1.0, 1.6]) turns clipped lamps/skies neon magenta!
    // Reconstruct clipped Green smoothly from R/B before applying the Camera->Display P3 matrix.
    float wbMin = min(u.wbMultipliers.r, min(u.wbMultipliers.g, u.wbMultipliers.b));
    float wbMax = max(u.wbMultipliers.r, max(u.wbMultipliers.g, u.wbMultipliers.b));
    bool hasNonTrivialWB = (wbMax > wbMin * 1.08f);
    if (hasNonTrivialWB && camRaw.g > 0.70f) {
        float gSat = smoothstep(0.70f, 0.92f, camRaw.g);
        float rbAvg = 0.5f * (camWB.r + camWB.b);
        float rbMin = min(camWB.r, camWB.b);
        float gRecon = max(camWB.g, mix(rbMin, rbAvg, 0.65f));
        camWB.g = mix(camWB.g, gRecon, gSat);
    }

    // Stage 4B: Full 100% Achromatic Highlight Roll-Off for Saturated Sites (ZERO residual pink/magenta!)
    float maxPreWB  = max(camRaw.r, max(camRaw.g, camRaw.b));
    float minPreWB  = min(camRaw.r, min(camRaw.g, camRaw.b));
    float maxPostWB = max(camWB.r,  max(camWB.g,  camWB.b));
    float preClip = smoothstep(0.80f, 0.95f, maxPreWB);
    float broadbandBoost = smoothstep(0.32f, 0.62f, minPreWB) * smoothstep(1.02f, 1.38f, maxPostWB);
    float clipBlend = max(preClip, broadbandBoost);
    if (clipBlend > 1e-4f) {
        float neutralLum = max(camWB.g, max(camWB.r, camWB.b));
        camWB = mix(camWB, float3(neutralLum), clipBlend);
    }

    // Camera WB Linear RGB -> Linear Display P3 (D65) via DNG ColorMatrix/ForwardMatrix + Bradford
    float3 linP3 = float3(
        dot(u.camToP3Row0.rgb, camWB),
        dot(u.camToP3Row1.rgb, camWB),
        dot(u.camToP3Row2.rgb, camWB)
    );
    linP3 = clamp(drSafeF3(linP3) * max(0.05f, u.exposureGain), float3(0.0f), float3(12.0f));

    outLinearP3Full.write(float4(linP3, 1.0f), gid);
}

// MARK: - Stage 5: 5-Level Gaussian/Laplacian Pyramid Local Tone Mapping (Mertens-Hasinoff Exposure Fusion)

// Generates virtual Short (highlight-safe) and Long (shadow-lifted) luminance + exposure weights at half-res (2016x1512)
kernel void drLTMBuildVirtualExposuresKernel(
    texture2d<float, access::sample> linearP3Full  [[texture(0)]],
    texture2d<float, access::write>  outShortLuma  [[texture(1)]],
    texture2d<float, access::write>  outLongLuma   [[texture(2)]],
    texture2d<float, access::write>  outShortW     [[texture(3)]],
    texture2d<float, access::write>  outLongW      [[texture(4)]],
    constant DRLTMExposureUniforms&  u             [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.width || gid.y >= u.height) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(float(u.width), float(u.height));
    float3 rgb = max(float3(0.0f), drSafeF3(linearP3Full.sample(s, uv).rgb));
    float linY = max(1e-5f, 0.2126f * rgb.r + 0.7152f * rgb.g + 0.0722f * rgb.b);

    // Virtual Short Exposure: C1-continuous asymptotic highlight shoulder (never clips hard to #FFFFFF!)
    float hNorm = clamp(u.highlightCompress / 1.5f, 0.0f, 1.0f);
    float shortKnee = mix(0.72f, 0.42f, hNorm);
    float shortLin = drFilmicShoulder(linY, shortKnee);
    float shortGamma = drP3OETF(shortLin);

    // Virtual Long Exposure: shadow-selective lift with crisp black-floor anchor
    // (protects true deep blacks from washing into milky gray haze while cleanly opening mid-shadows!)
    float blackAnchor = smoothstep(0.0005f, 0.012f, linY);
    float effShadowGain = mix(1.0f, exp2(clamp(u.shadowLift, 0.0f, 1.5f) * 1.85f), blackAnchor);
    float longLin = drFilmicShoulder(linY * effShadowGain, 0.52f);
    float longGamma = drP3OETF(longLin);

    // Mertens well-exposedness weights concentrated cleanly into underexposed shadow zones
    // (keeps midtone contrast and rich color depth intact instead of flattening the whole scene!)
    float wS = exp(-0.5f * pow((shortGamma - 0.52f) / 0.24f, 2.0f)) + 0.04f;
    float shadowMask = smoothstep(0.62f, 0.12f, shortGamma) * smoothstep(0.01f, 0.08f, shortGamma);
    float wL = exp(-0.5f * pow((longGamma - 0.50f) / 0.25f, 2.0f))
             * clamp(u.shadowLift * 1.35f, 0.0f, 2.0f)
             * mix(0.18f, 1.0f, shadowMask);
    float invSum = 1.0f / max(1e-4f, wS + wL);
    wS *= invSum;
    wL *= invSum;

    outShortLuma.write(float4(shortGamma, 0.0f, 0.0f, 1.0f), gid);
    outLongLuma.write(float4(longGamma, 0.0f, 0.0f, 1.0f), gid);
    outShortW.write(float4(wS, 0.0f, 0.0f, 1.0f), gid);
    outLongW.write(float4(wL, 0.0f, 0.0f, 1.0f), gid);
}

// Reconstructs one Laplacian pyramid fusion level: out(L) = upsample(fused(L+1)) + wS*(S - up(S_next)) + wL*(L - up(L_next))
kernel void drLTMFuseLaplacianLevelKernel(
    texture2d<float, access::read>   shortCurr    [[texture(0)]],
    texture2d<float, access::sample> shortCoarse  [[texture(1)]],
    texture2d<float, access::read>   longCurr     [[texture(2)]],
    texture2d<float, access::sample> longCoarse   [[texture(3)]],
    texture2d<float, access::read>   weightS      [[texture(4)]],
    texture2d<float, access::read>   weightL      [[texture(5)]],
    texture2d<float, access::sample> fusedCoarse  [[texture(6)]],
    texture2d<float, access::write>  outFusedCurr [[texture(7)]],
    constant DRLTMFuseLevelUniforms& u            [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.width || gid.y >= u.height) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(float(u.width), float(u.height));

    float sC = shortCurr.read(gid).r;
    float lC = longCurr.read(gid).r;
    float wS = weightS.read(gid).r;
    float wL = weightL.read(gid).r;
    float invW = 1.0f / max(1e-4f, wS + wL);
    wS *= invW;
    wL *= invW;

    if (u.levelIndex == 4u) {
        // Coarsest base level: direct weighted blend
        float baseVal = wS * sC + wL * lC;
        outFusedCurr.write(float4(clamp(baseVal, 0.0f, 1.2f), 0.0f, 0.0f, 1.0f), gid);
        return;
    }

    float lapS = sC - shortCoarse.sample(s, uv).r;
    float lapL = lC - longCoarse.sample(s, uv).r;
    // Mid-band local contrast enhancement controlled cleanly by XML tone.localContrast (zero halos!)
    float bandGain = 1.0f + ((u.levelIndex >= 1u && u.levelIndex <= 3u) ? (u.localContrastBoost * 0.28f) : 0.0f);
    float fusedLap = (wS * lapS + wL * lapL) * bandGain;
    float upCoarse = fusedCoarse.sample(s, uv).r;
    float outVal = clamp(upCoarse + fusedLap, 0.0f, 1.25f);
    outFusedCurr.write(float4(outVal, 0.0f, 0.0f, 1.0f), gid);
}

// MARK: - Stage 6: Apply LTM Gain + Display P3 OETF + LMC 8.4 Split Chroma/Luma Bilateral Denoise

kernel void drApplyLTMAndP3OETFKernel(
    texture2d<float, access::read>   linearP3Full [[texture(0)]],
    texture2d<float, access::sample> ltmFusedHalf [[texture(1)]],
    texture2d<float, access::write>  outP3Gamma   [[texture(2)]],
    constant DRSplitDenoiseUniforms& u            [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.fullWidth || gid.y >= u.fullHeight) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(float(u.fullWidth), float(u.fullHeight));

    float3 linRGB = max(float3(0.0f), drSafeF3(linearP3Full.read(gid).rgb));
    float linY = max(1e-5f, 0.2126f * linRGB.r + 0.7152f * linRGB.g + 0.0722f * linRGB.b);

    // Apply uniform-luma C1 filmic highlight shoulder so hue NEVER twists in bright skies/speculars
    float hNorm = clamp(u.highlightCompress / 1.5f, 0.0f, 1.0f);
    float shoulderKnee = mix(0.78f, 0.48f, hNorm);
    float shoulderY = drFilmicShoulder(linY, shoulderKnee);
    float shoulderScale = shoulderY / linY;
    float3 compressedRGB = linRGB * shoulderScale;

    // Filmic optical highlight rolloff: extreme HDR light sources (>1.0 linear) desaturate gracefully toward pure white
    // (like Kodak Vision3 / ACES / Pixel HDR+) instead of hard-clipping or tinting magenta/cyan!
    float maxPreRoll = max(linRGB.r, max(linRGB.g, linRGB.b));
    if (maxPreRoll > 1.05f) {
        float hlDesat = smoothstep(1.05f, 2.60f, maxPreRoll) * 0.72f;
        compressedRGB = mix(compressedRGB, float3(shoulderY), hlDesat);
    }

    // Apply Laplacian LTM luminance gain directly in LINEAR Display P3 to preserve exact chromaticity (R:G:B ratios)
    // across shadows, midtones & highlights — ZERO gamma-space color washout, ZERO shadow desaturation!
    float targetGammaY = clamp(drSafeF(ltmFusedHalf.sample(s, uv).r), 0.0f, 1.0f);
    float targetLinY = drP3EOTF(targetGammaY);
    float linRatio = clamp(targetLinY / max(1e-4f, shoulderY), 0.25f, 6.0f);
    float3 liftedLinRGB = compressedRGB * linRatio;

    // Soft per-channel Display P3 gamut ceiling rolloff (keeps saturated reds/blues rich without harsh clipping)
    float maxComp = max(liftedLinRGB.r, max(liftedLinRGB.g, liftedLinRGB.b));
    if (maxComp > 0.96f) {
        float rolledMax = drFilmicShoulder(maxComp, 0.86f);
        liftedLinRGB *= (rolledMax / maxComp);
    }

    float3 outGammaRGB = drP3OETF3(liftedLinRGB);
    outP3Gamma.write(float4(clamp(drSafeF3(outGammaRGB), 0.0f, 1.0f), 1.0f), gid);
}

kernel void drSplitLumaChromaDenoiseKernel(
    texture2d<float, access::read>  inP3Gamma  [[texture(0)]],
    texture2d<float, access::write> outDenoised [[texture(1)]],
    constant DRSplitDenoiseUniforms& u         [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.fullWidth || gid.y >= u.fullHeight) return;

    int W = int(u.fullWidth);
    int H = int(u.fullHeight);
    int gx = int(gid.x);
    int gy = int(gid.y);

    float3 centerRGB = inP3Gamma.read(gid).rgb;
    float3 centerYCC = drRGBToYCbCr(centerRGB);

    // 1. CHROMA DENOISE (strong, edge-guided on Cb/Cr to wipe out color blotches cleanly!)
    float outCb = centerYCC.y;
    float outCr = centerYCC.z;
    if (u.chromaStrength > 0.005f) {
        float cStr = u.chromaStrength;
        int rad = clamp(int(round(u.chromaRadius)), 1, 4);
        float stepPx = (rad >= 3) ? 1.5f : 1.0f;
        float invSpatial = 1.0f / max(0.5f, 2.0f * u.chromaRadius * u.chromaRadius);
        float sigmaChroma = 0.045f * cStr + 0.012f;
        float invRangeC = 1.0f / (2.0f * sigmaChroma * sigmaChroma);
        float sigmaLumaGuide = 0.095f; // Keeps colors strictly inside object boundaries!
        float invGuideY = 1.0f / (2.0f * sigmaLumaGuide * sigmaLumaGuide);

        float2 sumC = float2(centerYCC.y, centerYCC.z);
        float sumW = 1.0f;
        for (int dy = -2; dy <= 2; ++dy) {
            int ny = clamp(gy + int(round(float(dy) * stepPx)), 0, H - 1);
            for (int dx = -2; dx <= 2; ++dx) {
                if (dx == 0 && dy == 0) continue;
                int nx = clamp(gx + int(round(float(dx) * stepPx)), 0, W - 1);
                float3 sYCC = drRGBToYCbCr(inP3Gamma.read(uint2(uint(nx), uint(ny))).rgb);
                float dY = sYCC.x - centerYCC.x;
                float2 dC = float2(sYCC.y - centerYCC.y, sYCC.z - centerYCC.z);
                float dist2 = float(dx * dx + dy * dy) * (stepPx * stepPx);
                float w = exp(-dist2 * invSpatial - (dY * dY) * invGuideY - dot(dC, dC) * invRangeC);
                sumC += float2(sYCC.y, sYCC.z) * w;
                sumW += w;
            }
        }
        float2 filtC = sumC / sumW;
        float blendC = clamp(cStr, 0.0f, 1.0f);
        outCb = mix(centerYCC.y, filtC.x, blendC);
        outCr = mix(centerYCC.z, filtC.y, blendC);
    }

    // 2. LUMA DENOISE (intentionally LOW/GENTLE or 0.0 in crisp LMC presets to keep real fine texture!)
    float outY = centerYCC.x;
    if (u.lumaStrength > 0.005f) {
        // Stronger edge preservation shrinks sigmaLuma so hair/text/edges NEVER turn into oil-painting!
        float sigmaY = (0.042f * u.lumaStrength) / max(0.25f, u.lumaEdgePreserve);
        float invRangeY = 1.0f / max(1e-6f, 2.0f * sigmaY * sigmaY);
        float sumY = centerYCC.x;
        float sumW = 1.0f;

        for (int dy = -1; dy <= 1; ++dy) {
            int ny = clamp(gy + dy, 0, H - 1);
            for (int dx = -1; dx <= 1; ++dx) {
                if (dx == 0 && dy == 0) continue;
                int nx = clamp(gx + dx, 0, W - 1);
                float sY = dot(inP3Gamma.read(uint2(uint(nx), uint(ny))).rgb, float3(0.2126f, 0.7152f, 0.0722f));
                float dY = sY - centerYCC.x;
                float wSpat = ((dx == 0 || dy == 0) ? 0.50f : 0.25f);
                float w = wSpat * exp(-(dY * dY) * invRangeY);
                sumY += sY * w;
                sumW += w;
            }
        }
        float filtY = sumY / sumW;
        // `preserveFineGrain` restores delicate natural micro-grain & fine fiber crispness
        float effBlend = clamp(u.lumaStrength * (1.0f - 0.55f * u.preserveFineGrain), 0.0f, 0.92f);
        outY = mix(centerYCC.x, filtY, effBlend);
    }

    float3 outRGB = clamp(drYCbCrToRGB(float3(outY, outCb, outCr)), 0.0f, 1.0f);
    outDenoised.write(float4(outRGB, 1.0f), gid);
}

// MARK: - Stage 7: LMC 8.4 Libpatcher Finish — 3-Scale Frequency Sharpening (Halo-Clamped) + Tone Curve + Color + 3D LUT

static inline float drSampleToneCurve256(constant float* lut, float v) {
    float fi = clamp(v, 0.0f, 1.0f) * 255.0f;
    uint a = min(255u, uint(floor(fi)));
    uint b = min(255u, a + 1u);
    return mix(lut[a], lut[b], fi - float(a));
}

kernel void drMultiScaleSharpenToneLUTKernel(
    texture2d<float, access::read>   inDenoised   [[texture(0)]],
    texture2d<float, access::write>  outFinalBGRA [[texture(1)]],
    texture3d<float, access::sample> lut3DTex     [[texture(2)]],
    constant float*                  toneCurve256 [[buffer(0)]],
    constant DRFinishUniforms&       u            [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.width || gid.y >= u.height) return;

    int W = int(u.width);
    int H = int(u.height);
    int gx = int(gid.x);
    int gy = int(gid.y);

    float3 centerRGB = inDenoised.read(gid).rgb;
    float3 centerYCC = drRGBToYCbCr(centerRGB);
    float centerY = centerYCC.x;

    // 1. 3-Scale À-Trous Frequency Decomposition on Luma Y ONLY (never amplifies chroma noise!)
    float minY = centerY;
    float maxY = centerY;
    float blurFine = 0.0f;
    const float k3[3][3] = {
        { 0.0625f, 0.125f, 0.0625f },
        { 0.125f,  0.25f,  0.125f  },
        { 0.0625f, 0.125f, 0.0625f }
    };
    for (int dy = -1; dy <= 1; ++dy) {
        int ny = clamp(gy + dy, 0, H - 1);
        for (int dx = -1; dx <= 1; ++dx) {
            int nx = clamp(gx + dx, 0, W - 1);
            float yv = dot(inDenoised.read(uint2(uint(nx), uint(ny))).rgb, float3(0.2126f, 0.7152f, 0.0722f));
            minY = min(minY, yv);
            maxY = max(maxY, yv);
            blurFine += yv * k3[dy + 1][dx + 1];
        }
    }

    // Medium scale (radius 2px, 8-tap symmetric ring + center)
    const int2 ring2[8] = {
        int2(-2,  0), int2( 2,  0), int2( 0, -2), int2( 0,  2),
        int2(-2, -2), int2( 2, -2), int2(-2,  2), int2( 2,  2)
    };
    float blurMed = centerY * 0.20f;
    for (int i = 0; i < 8; ++i) {
        int nx = clamp(gx + ring2[i].x, 0, W - 1);
        int ny = clamp(gy + ring2[i].y, 0, H - 1);
        float yv = dot(inDenoised.read(uint2(uint(nx), uint(ny))).rgb, float3(0.2126f, 0.7152f, 0.0722f));
        blurMed += yv * 0.10f;
    }

    // Coarse micro-contrast scale (radius 5px, 8-tap symmetric ring + center)
    const int2 ring5[8] = {
        int2(-5,  0), int2( 5,  0), int2( 0, -5), int2( 0,  5),
        int2(-4, -4), int2( 4, -4), int2(-4,  4), int2( 4,  4)
    };
    float blurCoarse = centerY * 0.20f;
    for (int i = 0; i < 8; ++i) {
        int nx = clamp(gx + ring5[i].x, 0, W - 1);
        int ny = clamp(gy + ring5[i].y, 0, H - 1);
        float yv = dot(inDenoised.read(uint2(uint(nx), uint(ny))).rgb, float3(0.2126f, 0.7152f, 0.0722f));
        blurCoarse += yv * 0.10f;
    }

    float fineBand   = centerY - blurFine;
    float medBand    = blurFine - blurMed;
    float coarseBand = blurMed - blurCoarse;

    // Soft noise-floor coring: prevents sharpening flat noisy skies or smooth skin!
    float floorThresh = max(0.0005f, u.noiseThreshold);
    float fineMask = smoothstep(floorThresh, floorThresh * 3.0f, abs(fineBand));
    float medMask  = smoothstep(floorThresh * 0.8f, floorThresh * 2.5f, abs(medBand));

    float rawBoost =
        u.sharpnessFine   * fineBand   * fineMask * 1.15f +
        u.sharpnessMedium * medBand    * medMask  * 0.85f +
        u.microContrast   * coarseBand * 0.65f;

    // Shadow-safe asymmetric halo clamp (kills Apple-style bright/dark ringing around edges!)
    float shadowDamp = mix(0.32f, 0.88f, smoothstep(0.05f, 0.40f, centerY));
    float dampedBoost = (rawBoost < 0.0f) ? (rawBoost * shadowDamp) : rawBoost;
    float sharpY = clamp(
        centerY + dampedBoost,
        max(0.0f, minY - u.haloClampLimit * shadowDamp),
        min(1.0f, maxY + u.haloClampLimit)
    );

    float3 rgb = clamp(drYCbCrToRGB(float3(sharpY, centerYCC.y, centerYCC.z)), 0.0f, 1.0f);

    // 2. Apply 256-Entry Monotonic Cubic Hermite Tone Curve LUT (preserving chromaticity!)
    float preY = max(1e-5f, 0.2126f * rgb.r + 0.7152f * rgb.g + 0.0722f * rgb.b);
    float curvedY = drSampleToneCurve256(toneCurve256, preY);
    // Blend 65% luminance-scaled + 35% per-channel curve for natural filmic contrast & clean highlights
    float3 perChCurved = float3(
        drSampleToneCurve256(toneCurve256, rgb.r),
        drSampleToneCurve256(toneCurve256, rgb.g),
        drSampleToneCurve256(toneCurve256, rgb.b)
    );
    float3 lumScaled = clamp(rgb * (curvedY / preY), 0.0f, 1.0f);
    rgb = mix(lumScaled, perChCurved, 0.35f);

    // 3. Perceptual Saturation & Skin-Safe Vibrance
    float curY = 0.2126f * rgb.r + 0.7152f * rgb.g + 0.0722f * rgb.b;
    float maxCh = max(rgb.r, max(rgb.g, rgb.b));
    float minCh = min(rgb.r, min(rgb.g, rgb.b));
    float curSat = (maxCh > 1e-4f) ? ((maxCh - minCh) / maxCh) : 0.0f;
    // Skin-hue protection (softens vibrance where R > G > B in warm flesh zone)
    float skinLike = smoothstep(0.02f, 0.16f, rgb.r - rgb.g) * smoothstep(0.01f, 0.14f, rgb.g - rgb.b);
    float vibBoost = u.vibrance * (1.0f - curSat) * (1.0f - 0.55f * skinLike);
    float totalSat = clamp(u.saturation + vibBoost, 0.0f, 2.0f);
    rgb = clamp(mix(float3(curY), rgb, totalSat), 0.0f, 1.0f);

    // 4. Optional Hardware Trilinear 3D .cube LUT
    if (u.hasLUT != 0u && u.lutIntensity > 0.001f) {
        constexpr sampler lutSamp(coord::normalized, address::clamp_to_edge, filter::linear);
        float3 lutCol = lut3DTex.sample(lutSamp, rgb).rgb;
        rgb = clamp(mix(rgb, lutCol, clamp(u.lutIntensity, 0.0f, 1.0f)), 0.0f, 1.0f);
    }

    // 5. Bake EXIF orientation (1..8) directly on GPU during final write (saves 48.8 MB CPU CGContext!)
    uint2 dstCoord = gid;
    switch (u.exifOrientation) {
        case 2: // Flip H
            dstCoord = uint2(u.width - 1u - gid.x, gid.y);
            break;
        case 3: // Rotate 180
            dstCoord = uint2(u.width - 1u - gid.x, u.height - 1u - gid.y);
            break;
        case 4: // Flip V
            dstCoord = uint2(gid.x, u.height - 1u - gid.y);
            break;
        case 5: // Transpose
            dstCoord = uint2(gid.y, gid.x);
            break;
        case 6: // Rotate 90 CW (standard iPhone portrait rear camera)
            dstCoord = uint2(u.height - 1u - gid.y, gid.x);
            break;
        case 7: // Transverse
            dstCoord = uint2(u.height - 1u - gid.y, u.width - 1u - gid.x);
            break;
        case 8: // Rotate 90 CCW
            dstCoord = uint2(gid.y, u.width - 1u - gid.x);
            break;
        default:
            dstCoord = gid;
            break;
    }
    if (dstCoord.x < u.outWidth && dstCoord.y < u.outHeight) {
        outFinalBGRA.write(float4(clamp(drSafeF3(rgb), 0.0f, 1.0f), 1.0f), dstCoord);
    }
}
