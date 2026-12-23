//
//  ScreenCleanMetalShaders.metal
//  AISmartFramingCamera
//

#include <metal_stdlib>
using namespace metal;

struct SCCommonUniforms {
    uint width;
    uint height;
    float scaleFactor;        // shortSide / 1080.0 (1.0 for 1080p video, ~2.8 for 12MP still)
    float isoStrength;        // normalized [0.0, 1.0] sensor noise floor estimate from ISO
    float gridBoost;          // master intensity [0.0, 1.5]
    float casStrength;        // band-limited contrast adaptive sharpening strength
    float ditherAmplitude;    // subtle organic luma micro-dither amplitude
    uint isStill;             // 1 for high-res still (dual-stride grid scan), 0 for video
    uint frameIndex;          // temporal seed & frame counter
    float temporalMaxAlpha;   // max history weight for video temporal accumulation
    uint pad0;
    float pad1;
};

struct SCDownsampleUniforms {
    uint srcWidth;
    uint srcHeight;
    uint dstWidth;
    uint dstHeight;
};

struct SCChromaLevelUniforms {
    uint width;
    uint height;
    float sigmaSpatial;
    float sigmaLuma;
    float sigmaChroma;
    float deadZoneBase;
    float deadZoneGrid;
    float coarseBlend;        // 0.0 at coarsest level, >0 when fusing upsampled coarser chroma
    uint hasCoarse;
    uint pad0;
    uint pad1;
    uint pad2;
};

struct SCTileMatchUniforms {
    uint width;
    uint height;
    uint tileSize;
    uint numTilesX;
    uint numTilesY;
    int searchRadius;
    uint pad0;
    uint pad1;
};

struct SCTileMotion {
    float dx;
    float dy;
    float sad;
    float lumaBias;
};

static inline float3 rgbToYCbCr709(float3 rgb) {
    float y = clamp(0.2126f * rgb.r + 0.7152f * rgb.g + 0.0722f * rgb.b, 0.0f, 1.0f);
    float cb = (rgb.b - y) / 1.8556f;
    float cr = (rgb.r - y) / 1.5748f;
    return float3(y, cb, cr);
}

static inline float3 yCbCr709ToRGB(float3 ycc) {
    float r = ycc.x + 1.5748f * ycc.z;
    float g = ycc.x - 0.187324f * ycc.y - 0.468124f * ycc.z;
    float b = ycc.x + 1.8556f * ycc.y;
    return clamp(float3(r, g, b), 0.0f, 1.0f);
}

static inline float3 readSourceRGB(texture2d<float, access::read> tex, int2 coord, int2 dims) {
    int2 c = clamp(coord, int2(0), dims - int2(1));
    // Metal handles BGRA<->RGBA channel swizzle natively for .bgra8Unorm textures
    return tex.read(uint2(c)).rgb;
}

static inline float evaluatePeriodicStride(
    texture2d<float, access::read> srcTex,
    int2 p,
    int2 dims,
    int stride
) {
    float hY[7];
    float vY[7];
    float hMean = 0.0f;
    float vMean = 0.0f;

    for (int i = 0; i < 7; ++i) {
        int offset = (i - 3) * stride;
        float3 hRGB = readSourceRGB(srcTex, p + int2(offset, 0), dims);
        float3 vRGB = readSourceRGB(srcTex, p + int2(0, offset), dims);
        hY[i] = 0.2126f * hRGB.r + 0.7152f * hRGB.g + 0.0722f * hRGB.b;
        vY[i] = 0.2126f * vRGB.r + 0.7152f * vRGB.g + 0.0722f * vRGB.b;
        hMean += hY[i];
        vMean += vY[i];
    }
    hMean /= 7.0f;
    vMean /= 7.0f;

    float hFlips = 0.0f;
    float vFlips = 0.0f;
    float hAltEnergy = 0.0f;
    float vAltEnergy = 0.0f;

    for (int i = 1; i < 7; ++i) {
        float ha = hY[i - 1] - hMean;
        float hb = hY[i] - hMean;
        if (ha * hb < 0.0f && abs(hb - ha) > 0.014f) {
            hFlips += 1.0f;
            hAltEnergy += min(abs(ha), abs(hb));
        }
        float va = vY[i - 1] - vMean;
        float vb = vY[i] - vMean;
        if (va * vb < 0.0f && abs(vb - va) > 0.014f) {
            vFlips += 1.0f;
            vAltEnergy += min(abs(va), abs(vb));
        }
    }

    // Periodic display lattice flips >= 3 times across 7 samples; isolated thin text flips <= 2
    float hGate = smoothstep(2.4f, 4.4f, hFlips) * smoothstep(0.015f, 0.11f, hAltEnergy);
    float vGate = smoothstep(2.4f, 4.4f, vFlips) * smoothstep(0.015f, 0.11f, vAltEnergy);
    float macroStepH = abs((hY[6] + hY[5]) - (hY[0] + hY[1])) * 0.5f;
    float macroStepV = abs((vY[6] + vY[5]) - (vY[0] + vY[1])) * 0.5f;
    float hScore = hGate * (1.0f - smoothstep(0.28f, 0.65f, macroStepH));
    float vScore = vGate * (1.0f - smoothstep(0.28f, 0.65f, macroStepV));
    return clamp(max(hScore, vScore) + 0.35f * min(hScore, vScore), 0.0f, 1.0f);
}

// MARK: - Stage 0 & 1: RGB -> YCbCr + Screen Pixel-Grid Confidence Detector

kernel void scConvertAndDetectGridKernel(
    texture2d<float, access::read> srcTex [[texture(0)]],
    texture2d<float, access::write> outYCbCrGrid [[texture(1)]],
    constant SCCommonUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.width || gid.y >= u.height) { return; }

    int2 dims = int2(u.width, u.height);
    int2 p = int2(gid);
    float3 centerRGB = readSourceRGB(srcTex, p, dims);
    float3 centerYCC = rgbToYCbCr709(centerRGB);

    float periodic = evaluatePeriodicStride(srcTex, p, dims, 1);
    if (u.isStill != 0 && u.scaleFactor > 1.35f) {
        int stride2 = max(2, int(round(u.scaleFactor * 0.72f)));
        float periodicCoarse = evaluatePeriodicStride(srcTex, p, dims, stride2);
        periodic = max(periodic, periodicCoarse);
    }

    // High-frequency RGB subpixel chroma oscillation cue
    int cStep = u.isStill != 0 ? max(1, int(round(u.scaleFactor * 0.5f))) : 1;
    float3 cL = rgbToYCbCr709(readSourceRGB(srcTex, p + int2(-cStep, 0), dims));
    float3 cR = rgbToYCbCr709(readSourceRGB(srcTex, p + int2( cStep, 0), dims));
    float3 cU = rgbToYCbCr709(readSourceRGB(srcTex, p + int2(0, -cStep), dims));
    float3 cD = rgbToYCbCr709(readSourceRGB(srcTex, p + int2(0,  cStep), dims));

    float2 cLap = 4.0f * centerYCC.yz - (cL.yz + cR.yz + cU.yz + cD.yz);
    float chromaOsc = length(cLap);
    float chromaMag = length(centerYCC.yz);
    float subpixelScore = smoothstep(0.025f, 0.14f, chromaOsc / (1.0f + 2.2f * chromaMag));

    float rawGrid = clamp((0.72f * periodic + 0.42f * subpixelScore) * u.gridBoost, 0.0f, 1.0f);
    outYCbCrGrid.write(float4(centerYCC, rawGrid), gid);
}

// MARK: - Pyramid 2x2 Box Downsample

kernel void scDownsample2x2Kernel(
    texture2d<float, access::sample> srcTex [[texture(0)]],
    texture2d<float, access::write> dstTex [[texture(1)]],
    constant SCDownsampleUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.dstWidth || gid.y >= u.dstHeight) { return; }

    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(u.dstWidth, u.dstHeight);
    float2 halfTexel = 0.5f / float2(u.srcWidth, u.srcHeight);

    float4 s00 = srcTex.sample(s, uv + float2(-halfTexel.x, -halfTexel.y));
    float4 s10 = srcTex.sample(s, uv + float2( halfTexel.x, -halfTexel.y));
    float4 s01 = srcTex.sample(s, uv + float2(-halfTexel.x,  halfTexel.y));
    float4 s11 = srcTex.sample(s, uv + float2( halfTexel.x,  halfTexel.y));

    dstTex.write(0.25f * (s00 + s10 + s01 + s11), gid);
}

// MARK: - Stage 1b: Smooth Screen-Grid Mask at 1/4 Resolution

kernel void scSmoothGridMaskKernel(
    texture2d<float, access::read> inQuarter [[texture(0)]],
    texture2d<float, access::write> outQuarter [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = inQuarter.get_width();
    uint h = inQuarter.get_height();
    if (gid.x >= w || gid.y >= h) { return; }

    static constant float kGauss5[5] = { 0.0625f, 0.25f, 0.375f, 0.25f, 0.0625f };
    int2 dims = int2(w, h);
    int2 center = int2(gid);
    float4 base = inQuarter.read(gid);

    float sumMask = 0.0f;
    float maxLocal = base.a;
    for (int dy = -2; dy <= 2; ++dy) {
        float wy = kGauss5[dy + 2];
        for (int dx = -2; dx <= 2; ++dx) {
            int2 q = clamp(center + int2(dx, dy), int2(0), dims - int2(1));
            float m = inQuarter.read(uint2(q)).a;
            sumMask += m * wy * kGauss5[dx + 2];
            maxLocal = max(maxLocal, m);
        }
    }
    // Slight dilation keeps the mask continuous across flat white patches inside a photographed screen
    float coherentMask = clamp(0.75f * sumMask + 0.25f * maxLocal, 0.0f, 1.0f);
    outQuarter.write(float4(base.rgb, coherentMask), gid);
}

// MARK: - Stage 2: Multi-Scale Cross-Bilateral Chroma Demoire

kernel void scChromaCrossBilateralKernel(
    texture2d<float, access::read> currLevel [[texture(0)]],
    texture2d<float, access::sample> coarseClean [[texture(1)]],
    texture2d<float, access::sample> smoothMaskQuarter [[texture(2)]],
    texture2d<float, access::write> outLevel [[texture(3)]],
    constant SCChromaLevelUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.width || gid.y >= u.height) { return; }

    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    int2 dims = int2(u.width, u.height);
    int2 p = int2(gid);
    float2 uv = (float2(gid) + 0.5f) / float2(u.width, u.height);

    float4 center = currLevel.read(gid);
    float gridMask = clamp(max(center.a, smoothMaskQuarter.sample(linSampler, uv).a), 0.0f, 1.0f);

    float2 startChroma = center.yz;
    if (u.hasCoarse != 0) {
        float4 coarseVal = coarseClean.sample(linSampler, uv);
        float dYCoarse = abs(center.x - coarseVal.x);
        float dCCoarse = length(center.yz - coarseVal.yz);
        float deadZ = mix(u.deadZoneBase, u.deadZoneGrid, gridMask);
        float lumaAgree = exp(-(dYCoarse * dYCoarse) / (2.0f * u.sigmaLuma * u.sigmaLuma));
        float excessC = max(0.0f, dCCoarse - deadZ);
        float chromaAgree = exp(-(excessC * excessC) / (2.0f * u.sigmaChroma * u.sigmaChroma));
        float fuseW = u.coarseBlend * lumaAgree * chromaAgree * mix(0.35f, 1.0f, gridMask);
        startChroma = mix(center.yz, coarseVal.yz, clamp(fuseW, 0.0f, 0.92f));
    }

    float invTwoSigmaS2 = 1.0f / max(1e-4f, 2.0f * u.sigmaSpatial * u.sigmaSpatial);
    float invTwoSigmaY2 = 1.0f / max(1e-5f, 2.0f * u.sigmaLuma * u.sigmaLuma);
    float invTwoSigmaC2 = 1.0f / max(1e-5f, 2.0f * u.sigmaChroma * u.sigmaChroma);
    float deadZone = mix(u.deadZoneBase, u.deadZoneGrid, gridMask);

    float2 sumC = float2(0.0f);
    float sumW = 0.0f;

    for (int dy = -2; dy <= 2; ++dy) {
        for (int dx = -2; dx <= 2; ++dx) {
            int2 q = clamp(p + int2(dx, dy), int2(0), dims - int2(1));
            float4 sampleVal = currLevel.read(uint2(q));
            float dist2 = float(dx * dx + dy * dy);
            float dY = sampleVal.x - center.x;
            float dC = length(sampleVal.yz - startChroma);
            float dCExcess = max(0.0f, dC - deadZone);

            float w = exp(-dist2 * invTwoSigmaS2
                          - (dY * dY) * invTwoSigmaY2
                          - (dCExcess * dCExcess) * invTwoSigmaC2);
            sumC += sampleVal.yz * w;
            sumW += w;
        }
    }

    float2 cleanC = (sumW > 1e-5f) ? (sumC / sumW) : startChroma;
    // Fuse refined local chroma with coarser moire-free baseline on strong screen areas
    if (u.hasCoarse != 0) {
        cleanC = mix(cleanC, startChroma, 0.35f * gridMask);
    }

    outLevel.write(float4(center.x, cleanC.x, cleanC.y, gridMask), gid);
}

// MARK: - Stage 3a: Structure Tensor (Macro Edge Orientation + Coherence + Harris Corner Protection)

kernel void scStructureTensorRawKernel(
    texture2d<float, access::sample> inYCbCr [[texture(0)]],
    texture2d<float, access::write> outTensorRaw [[texture(1)]],
    constant SCCommonUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.width || gid.y >= u.height) { return; }

    constexpr sampler pixSampler(coord::pixel, address::clamp_to_edge, filter::linear);
    float stepPx = clamp(u.scaleFactor * 0.85f, 1.0f, 2.75f);
    float2 c = float2(gid) + 0.5f;

    // Scharr 3x3 at scale-normalized stride ignores subpixel grid while tracking true contours
    float tl = inYCbCr.sample(pixSampler, c + float2(-stepPx, -stepPx)).x;
    float tc = inYCbCr.sample(pixSampler, c + float2( 0.0f,   -stepPx)).x;
    float tr = inYCbCr.sample(pixSampler, c + float2( stepPx, -stepPx)).x;
    float ml = inYCbCr.sample(pixSampler, c + float2(-stepPx,  0.0f  )).x;
    float mc = inYCbCr.sample(pixSampler, c).x;
    float mr = inYCbCr.sample(pixSampler, c + float2( stepPx,  0.0f  )).x;
    float bl = inYCbCr.sample(pixSampler, c + float2(-stepPx,  stepPx)).x;
    float bc = inYCbCr.sample(pixSampler, c + float2( 0.0f,    stepPx)).x;
    float br = inYCbCr.sample(pixSampler, c + float2( stepPx,  stepPx)).x;

    float ix = (3.0f * (tr - tl) + 10.0f * (mr - ml) + 3.0f * (br - bl)) / 32.0f;
    float iy = (3.0f * (bl - tl) + 10.0f * (bc - tc) + 3.0f * (br - tr)) / 32.0f;
    float yMacro = (tl + 2.0f * tc + tr + 2.0f * ml + 4.0f * mc + 2.0f * mr + bl + 2.0f * bc + br) / 16.0f;

    outTensorRaw.write(float4(ix * ix, iy * iy, ix * iy, yMacro), gid);
}

kernel void scStructureTensorSolveKernel(
    texture2d<float, access::read> inTensorRaw [[texture(0)]],
    texture2d<float, access::write> outFeatures [[texture(1)]],
    constant SCCommonUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.width || gid.y >= u.height) { return; }

    static constant float kW[5] = { 0.0625f, 0.25f, 0.375f, 0.25f, 0.0625f };
    int2 dims = int2(u.width, u.height);
    int2 p = int2(gid);
    int step = max(1, int(round(u.scaleFactor * 0.7f)));

    float jxx = 0.0f;
    float jyy = 0.0f;
    float jxy = 0.0f;
    for (int dy = -2; dy <= 2; ++dy) {
        float wy = kW[dy + 2];
        for (int dx = -2; dx <= 2; ++dx) {
            int2 q = clamp(p + int2(dx * step, dy * step), int2(0), dims - int2(1));
            float4 t = inTensorRaw.read(uint2(q));
            float w = wy * kW[dx + 2];
            jxx += t.x * w;
            jyy += t.y * w;
            jxy += t.z * w;
        }
    }

    float trace = jxx + jyy;
    float diff = jxx - jyy;
    float disc = sqrt(max(0.0f, diff * diff + 4.0f * jxy * jxy));
    float lambda1 = 0.5f * (trace + disc);
    float lambda2 = 0.5f * (trace - disc);

    float coherence = (lambda1 - lambda2) / (lambda1 + lambda2 + 1e-5f);
    // Suppress false coherence on flat noise
    coherence *= smoothstep(0.00018f, 0.0018f, trace);

    float angle = 0.5f * atan2(2.0f * jxy, diff);
    float2 tangent = float2(-sin(angle), cos(angle));

    float det = jxx * jyy - jxy * jxy;
    float harris = det - 0.045f * trace * trace;
    float cornerProtect = smoothstep(0.00022f, 0.0018f, harris);

    outFeatures.write(float4(tangent.x, tangent.y, clamp(coherence, 0.0f, 1.0f), clamp(cornerProtect, 0.0f, 1.0f)), gid);
}

// MARK: - Stage 3b: Anisotropic Edge-Tangent Luma De-Pixelation & Noise Suppression

kernel void scAnisotropicLumaCleanKernel(
    texture2d<float, access::sample> inCleanChroma [[texture(0)]],
    texture2d<float, access::sample> inTensorRaw [[texture(1)]],
    texture2d<float, access::read> inFeatures [[texture(2)]],
    texture2d<float, access::write> outCleanYCbCr [[texture(3)]],
    constant SCCommonUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.width || gid.y >= u.height) { return; }

    constexpr sampler pixSampler(coord::pixel, address::clamp_to_edge, filter::linear);
    float2 centerPos = float2(gid) + 0.5f;

    float4 centerYCC = inCleanChroma.sample(pixSampler, centerPos);
    float centerMacroY = inTensorRaw.sample(pixSampler, centerPos).w;
    float4 feat = inFeatures.read(gid);

    float2 tangent = feat.xy;
    float tLen = length(tangent);
    tangent = (tLen > 1e-4f) ? (tangent / tLen) : float2(1.0f, 0.0f);
    float2 normal = float2(-tangent.y, tangent.x);

    float coherence = feat.z;
    float cornerProtect = feat.w;
    float gridMask = centerYCC.a;

    // Effective smoothing strength adapts to screen grid confidence + ISO noise floor
    float activeMask = clamp(max(gridMask, u.isoStrength * 0.65f) * u.gridBoost, 0.0f, 1.0f);
    float scale = clamp(u.scaleFactor, 0.85f, 3.0f);

    // Along-edge radius melts low-res stair-stepping; across-edge radius stays tight to prevent mushiness
    float cornerScale = 1.0f - 0.62f * cornerProtect;
    float isoR = mix(0.68f, 1.65f, activeMask) * scale * cornerScale;
    float edgeTangentR = mix(0.95f, 2.25f, activeMask) * scale * cornerScale;
    float edgeNormalR = mix(0.35f, 0.58f, activeMask) * scale * (1.0f - 0.45f * cornerProtect);

    float stepT = mix(isoR, edgeTangentR, coherence) * 0.5f;
    float stepN = mix(isoR, edgeNormalR, coherence) * 0.5f;

    // Range sigma uses band-separated Y_macro so periodic black-matrix grid averages cleanly while real text edges stop dead
    float sigmaMacro = mix(0.032f, 0.072f, activeMask) * (1.0f - 0.35f * coherence);
    float sigmaRaw = mix(0.060f, 0.145f, activeMask) * (1.0f - 0.35f * coherence);
    float invTwoSigmaM2 = 1.0f / max(1e-5f, 2.0f * sigmaMacro * sigmaMacro);
    float invTwoSigmaR2 = 1.0f / max(1e-5f, 2.0f * sigmaRaw * sigmaRaw);

    float sumY = 0.0f;
    float sumW = 0.0f;

    for (int j = -2; j <= 2; ++j) {
        float dn = float(j);
        for (int i = -2; i <= 2; ++i) {
            float dt = float(i);
            float2 offset = tangent * (dt * stepT) + normal * (dn * stepN);
            float2 samplePos = centerPos + offset;

            float sY = inCleanChroma.sample(pixSampler, samplePos).x;
            float sMacroY = inTensorRaw.sample(pixSampler, samplePos).w;

            float wSpatial = exp(-0.28f * (dt * dt + dn * dn));
            float dMacro = sMacroY - centerMacroY;
            float dRaw = sY - centerYCC.x;
            float wRange = exp(-(dMacro * dMacro) * invTwoSigmaM2 - (dRaw * dRaw) * invTwoSigmaR2 * 0.35f);

            float w = wSpatial * wRange;
            sumY += sY * w;
            sumW += w;
        }
    }

    float filteredY = (sumW > 1e-5f) ? (sumY / sumW) : centerYCC.x;

    // On non-screen low-ISO areas, blend gently to preserve natural organic micro-texture
    float blendRatio = clamp(mix(0.22f, 1.0f, activeMask), 0.0f, 1.0f);
    float outY = mix(centerYCC.x, filteredY, blendRatio);

    outCleanYCbCr.write(float4(outY, centerYCC.y, centerYCC.z, gridMask), gid);
}

// MARK: - Stage 4: Temporal Motion-Aligned Variance-Clamped Denoise (Live Photo .mov)

kernel void scTemporalTileBlockMatchKernel(
    texture2d<float, access::read> currQuarter [[texture(0)]],
    texture2d<float, access::read> prevQuarter [[texture(1)]],
    device SCTileMotion *outMotions [[buffer(0)]],
    constant SCTileMatchUniforms &u [[buffer(1)]],
    uint2 tileId [[thread_position_in_grid]]
) {
    if (tileId.x >= u.numTilesX || tileId.y >= u.numTilesY) { return; }

    int imgW = int(u.width);
    int imgH = int(u.height);
    int startX = int(tileId.x * u.tileSize);
    int startY = int(tileId.y * u.tileSize);

    // Estimate local mean luma of current tile to compensate mild PWM flicker
    float currSum = 0.0f;
    float currCount = 0.0f;
    for (uint py = 0; py < u.tileSize; py += 2) {
        int ry = startY + int(py);
        if (ry >= imgH) { continue; }
        for (uint px = 0; px < u.tileSize; px += 2) {
            int rx = startX + int(px);
            if (rx >= imgW) { continue; }
            currSum += currQuarter.read(uint2(rx, ry)).x;
            currCount += 1.0f;
        }
    }
    float currMean = currCount > 0.0f ? (currSum / currCount) : 0.0f;

    float bestSAD = 1e9f;
    int bestDx = 0;
    int bestDy = 0;
    float bestBias = 0.0f;
    int radius = u.searchRadius;

    for (int dy = -radius; dy <= radius; ++dy) {
        for (int dx = -radius; dx <= radius; ++dx) {
            float prevSum = 0.0f;
            float valid = 0.0f;
            for (uint py = 0; py < u.tileSize; py += 2) {
                int ry = startY + int(py);
                int sy = ry + dy;
                if (ry >= imgH || sy < 0 || sy >= imgH) { continue; }
                for (uint px = 0; px < u.tileSize; px += 2) {
                    int rx = startX + int(px);
                    int sx = rx + dx;
                    if (rx >= imgW || sx < 0 || sx >= imgW) { continue; }
                    prevSum += prevQuarter.read(uint2(sx, sy)).x;
                    valid += 1.0f;
                }
            }
            if (valid < 4.0f) { continue; }
            float lumaBias = clamp(currMean - (prevSum / valid), -0.06f, 0.06f);

            float sad = 0.0f;
            for (uint py = 0; py < u.tileSize; py += 2) {
                int ry = startY + int(py);
                int sy = ry + dy;
                if (ry >= imgH || sy < 0 || sy >= imgH) { continue; }
                for (uint px = 0; px < u.tileSize; px += 2) {
                    int rx = startX + int(px);
                    int sx = rx + dx;
                    if (rx >= imgW || sx < 0 || sx >= imgW) { continue; }
                    float cVal = currQuarter.read(uint2(rx, ry)).x;
                    float pVal = prevQuarter.read(uint2(sx, sy)).x + lumaBias;
                    sad += abs(cVal - pVal);
                }
            }
            float normSAD = sad / valid;
            if (normSAD < bestSAD) {
                bestSAD = normSAD;
                bestDx = dx;
                bestDy = dy;
                bestBias = lumaBias;
            }
        }
    }

    SCTileMotion m;
    m.dx = float(bestDx) * 4.0f;
    m.dy = float(bestDy) * 4.0f;
    m.sad = bestSAD;
    m.lumaBias = bestBias;
    outMotions[tileId.y * u.numTilesX + tileId.x] = m;
}

kernel void scTemporalClampedAccumKernel(
    texture2d<float, access::read> currClean [[texture(0)]],
    texture2d<float, access::sample> prevHistory [[texture(1)]],
    constant SCTileMotion *tileMotions [[buffer(0)]],
    constant SCTileMatchUniforms &tu [[buffer(1)]],
    constant SCCommonUniforms &u [[buffer(2)]],
    texture2d<float, access::write> outAccum [[texture(2)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.width || gid.y >= u.height) { return; }

    float4 curr = currClean.read(gid);
    if (u.frameIndex == 0 || u.temporalMaxAlpha <= 0.001f) {
        outAccum.write(curr, gid);
        return;
    }

    // Bilinearly interpolate coarse tile motion vector in quarter-tile grid
    float qx = float(gid.x) * 0.25f / float(tu.tileSize) - 0.5f;
    float qy = float(gid.y) * 0.25f / float(tu.tileSize) - 0.5f;
    int x0 = clamp(int(floor(qx)), 0, int(tu.numTilesX) - 1);
    int y0 = clamp(int(floor(qy)), 0, int(tu.numTilesY) - 1);
    int x1 = min(x0 + 1, int(tu.numTilesX) - 1);
    int y1 = min(y0 + 1, int(tu.numTilesY) - 1);
    float fx = clamp(qx - float(x0), 0.0f, 1.0f);
    float fy = clamp(qy - float(y0), 0.0f, 1.0f);

    SCTileMotion m00 = tileMotions[uint(y0) * tu.numTilesX + uint(x0)];
    SCTileMotion m10 = tileMotions[uint(y0) * tu.numTilesX + uint(x1)];
    SCTileMotion m01 = tileMotions[uint(y1) * tu.numTilesX + uint(x0)];
    SCTileMotion m11 = tileMotions[uint(y1) * tu.numTilesX + uint(x1)];

    float2 mv = mix(
        mix(float2(m00.dx, m00.dy), float2(m10.dx, m10.dy), fx),
        mix(float2(m01.dx, m01.dy), float2(m11.dx, m11.dy), fx),
        fy
    );
    float tileSAD = max(max(m00.sad, m10.sad), max(m01.sad, m11.sad));
    float lumaBias = mix(mix(m00.lumaBias, m10.lumaBias, fx), mix(m01.lumaBias, m11.lumaBias, fx), fy);

    float2 warpedPos = float2(gid) + 0.5f + mv;
    bool inBounds = (warpedPos.x >= 0.5f && warpedPos.x <= float(u.width) - 0.5f &&
                     warpedPos.y >= 0.5f && warpedPos.y <= float(u.height) - 0.5f);
    if (!inBounds || tileSAD > 0.095f) {
        outAccum.write(curr, gid);
        return;
    }

    constexpr sampler pixSampler(coord::pixel, address::clamp_to_edge, filter::linear);
    float4 hist = prevHistory.sample(pixSampler, warpedPos);
    hist.x = clamp(hist.x + lumaBias, 0.0f, 1.0f);

    // 3x3 neighborhood mean/std variance clamping prevents motion trails and ghosting
    int2 dims = int2(u.width, u.height);
    int2 p = int2(gid);
    float3 m1 = float3(0.0f);
    float3 m2 = float3(0.0f);
    for (int dy = -1; dy <= 1; ++dy) {
        for (int dx = -1; dx <= 1; ++dx) {
            int2 q = clamp(p + int2(dx, dy), int2(0), dims - int2(1));
            float3 v = currClean.read(uint2(q)).xyz;
            m1 += v;
            m2 += v * v;
        }
    }
    float3 mean = m1 / 9.0f;
    float3 sigma = sqrt(max(float3(0.0f), (m2 / 9.0f) - mean * mean));
    float3 gamma = float3(1.15f, 1.45f, 1.45f);
    float3 clampMin = mean - gamma * sigma - float3(0.006f, 0.008f, 0.008f);
    float3 clampMax = mean + gamma * sigma + float3(0.006f, 0.008f, 0.008f);
    float3 clampedHist = clamp(hist.xyz, clampMin, clampMax);

    float pixelDiff = abs(curr.x - hist.x) + 1.5f * length(curr.yz - hist.yz);
    float motionGate = (1.0f - smoothstep(0.025f, 0.085f, tileSAD))
                     * (1.0f - smoothstep(0.035f, 0.12f, pixelDiff));
    float alpha = clamp(u.temporalMaxAlpha * motionGate, 0.0f, u.temporalMaxAlpha);

    float3 blended = mix(curr.xyz, clampedHist, alpha);
    outAccum.write(float4(blended, curr.a), gid);
}

// MARK: - Stage 5: Band-Limited CAS Anti-"Bet" Micro-Contrast + Organic Micro-Dither -> Output RGB/BGRA

kernel void scBandLimitedCASOutputKernel(
    texture2d<float, access::read> inYCbCr [[texture(0)]],
    texture2d<float, access::read> inFeatures [[texture(1)]],
    texture2d<float, access::write> outRGBA [[texture(2)]],
    constant SCCommonUniforms &u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= u.width || gid.y >= u.height) { return; }

    int2 dims = int2(u.width, u.height);
    int2 p = int2(gid);
    float4 c = inYCbCr.read(gid);
    float4 feat = inFeatures.read(gid);

    float coherence = feat.z;
    float gridMask = c.a;

    // Evaluate band-limited CAS at scale-matched stride so sharpening enhances real edges/text, never residual grid
    int s = u.isStill != 0 ? max(1, int(round(u.scaleFactor * 0.65f))) : 1;
    float yN = inYCbCr.read(uint2(clamp(p + int2(0, -s), int2(0), dims - int2(1)))).x;
    float yS = inYCbCr.read(uint2(clamp(p + int2(0,  s), int2(0), dims - int2(1)))).x;
    float yW = inYCbCr.read(uint2(clamp(p + int2(-s, 0), int2(0), dims - int2(1)))).x;
    float yE = inYCbCr.read(uint2(clamp(p + int2( s, 0), int2(0), dims - int2(1)))).x;

    float minY = min(c.x, min(min(yN, yS), min(yW, yE)));
    float maxY = max(c.x, max(max(yN, yS), max(yW, yE)));

    // Contrast-adaptive weight tapers off in flat noisy areas and high-contrast extremes (zero halo)
    float localRange = maxY - minY;
    float adaptiveAmp = sqrt(clamp(min(minY, 1.0f - maxY) / max(maxY, 1e-4f), 0.0f, 1.0f));
    float edgeGate = smoothstep(0.015f, 0.075f, localRange) * mix(0.25f, 1.0f, coherence);
    float wPeak = -0.14f * u.casStrength * adaptiveAmp * edgeGate;

    float sharpenedY = (c.x + wPeak * (yN + yS + yW + yE)) / (1.0f + 4.0f * wPeak);
    float haloLimit = 0.045f;
    sharpenedY = clamp(sharpenedY, max(0.0f, minY - haloLimit), min(1.0f, maxY + haloLimit));

    // Ultra-subtle deterministic luma micro-dither prevents waxy 8-bit banding on smoothed screen patches
    float2 df = float2(gid) + float2(float(u.frameIndex % 17u) * 5.588238f, float(u.frameIndex % 13u) * 3.17157f);
    float ign = fract(52.9829189f * fract(0.06711056f * df.x + 0.00583715f * df.y)) - 0.5f;
    float dither = ign * u.ditherAmplitude * gridMask * (1.0f - 0.75f * coherence);

    float finalY = clamp(sharpenedY + dither, 0.0f, 1.0f);
    float3 rgb = yCbCr709ToRGB(float3(finalY, c.y, c.z));

    outRGBA.write(float4(rgb.r, rgb.g, rgb.b, 1.0f), gid);
}
