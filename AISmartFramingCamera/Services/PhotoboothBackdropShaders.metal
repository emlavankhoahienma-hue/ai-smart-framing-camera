#include <metal_stdlib>
using namespace metal;

struct PhotoboothMatteRefineUniforms {
    uint hasHistory;
    float stillBlend;
    float moveBlend;
    float _pad;
};

struct PhotoboothBackdropCompositeUniforms {
    float4 camAspectUV;      // (scaleX, scaleY, offsetX, offsetY) for resizeAspectFill camera UV
    float4 bgAspectUV;       // (scaleX, scaleY, offsetX, offsetY) for resizeAspectFill backdrop UV
    float4 lightWrapParams;  // (wrapR, wrapG, wrapB, wrapStrength)
    float4 edgeParams;       // (despillStrength, smoothLow, smoothHigh, isVideoRangeYUV)
};

// MARK: - Kernel 1: Anti-Aliased 3x3 Tent + Motion-Adaptive Temporal EMA Matte Refinement
// Eliminates 1px staircase jaggies and edge boiling while preventing ghost trails during movement.
kernel void photobooth_temporal_matte_refine(
    texture2d<float, access::sample> rawMaskTex [[texture(0)]],
    texture2d<float, access::sample> prevMaskTex [[texture(1)]],
    texture2d<float, access::write> outMaskTex [[texture(2)]],
    constant PhotoboothMatteRefineUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outMaskTex.get_width();
    uint h = outMaskTex.get_height();
    if (gid.x >= w || gid.y >= h) {
        return;
    }

    constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invSize = float2(1.0f / float(max(w, 1u)), 1.0f / float(max(h, 1u)));
    float2 uv = (float2(gid) + 0.5f) * invSize;

    // 3x3 Gaussian tent anti-aliasing on guided-filtered matte
    float c  = rawMaskTex.sample(linearClamp, uv).r;
    float l  = rawMaskTex.sample(linearClamp, uv + float2(-invSize.x, 0.0f)).r;
    float r  = rawMaskTex.sample(linearClamp, uv + float2( invSize.x, 0.0f)).r;
    float t  = rawMaskTex.sample(linearClamp, uv + float2(0.0f, -invSize.y)).r;
    float b  = rawMaskTex.sample(linearClamp, uv + float2(0.0f,  invSize.y)).r;
    float tl = rawMaskTex.sample(linearClamp, uv + float2(-invSize.x, -invSize.y)).r;
    float tr = rawMaskTex.sample(linearClamp, uv + float2( invSize.x, -invSize.y)).r;
    float bl = rawMaskTex.sample(linearClamp, uv + float2(-invSize.x,  invSize.y)).r;
    float br = rawMaskTex.sample(linearClamp, uv + float2( invSize.x,  invSize.y)).r;

    float curr = (c * 4.0f + (l + r + t + b) * 2.0f + (tl + tr + bl + br)) * (1.0f / 16.0f);

    float refined = curr;
    if (u.hasHistory != 0u) {
        float prev = prevMaskTex.sample(linearClamp, uv).r;
        float delta = abs(curr - prev);
        // Stable when standing still, snaps immediately when subject moves
        float moveWeight = smoothstep(0.045f, 0.22f, delta);
        float blend = mix(u.stillBlend, u.moveBlend, moveWeight);
        refined = mix(prev, curr, blend);
    }

    outMaskTex.write(float4(saturate(refined), 0.0f, 0.0f, 1.0f), gid);
}

// Helper: Inward color decontamination (erases real-room wall halo along hair/shoulder fringe)
// + subtle studio backdrop light wrap onto the outermost 2px silhouette band.
static inline float3 compositeStudioPixel(
    float3 fg,
    float3 fgInner,
    float3 bg,
    float3 bgSoft,
    float rawAlpha,
    float4 lightWrapParams,
    float4 edgeParams
) {
    float a = smoothstep(edgeParams.y, edgeParams.z, rawAlpha);

    // Semi-transparent transition band peaks at 1.0 when a == 0.5, 0.0 inside body & background
    float edgeBand = 4.0f * a * (1.0f - a);

    // Pull translucent hair/shoulder fringe RGB gently toward clean interior foreground to erase real-room color bleed
    float despillMix = saturate(edgeParams.x * (1.0f - a) * smoothstep(0.02f, 0.35f, a) * 1.35f);
    float3 cleanFg = mix(fg, fgInner, despillMix);

    // Subtle studio strobe light wrap from the chosen backdrop onto the outermost silhouette edge
    float3 ambientTint = mix(bgSoft, lightWrapParams.xyz, 0.30f);
    float wrapAmt = saturate(edgeBand * lightWrapParams.w);
    float3 wrappedFg = mix(cleanFg, max(cleanFg, ambientTint * 1.03f), wrapAmt);

    return mix(bg, wrappedFg, a);
}

// MARK: - Kernel 2A: Real-Time Zero-Copy BGRA Studio Backdrop Composite
kernel void photobooth_backdrop_composite_bgra(
    texture2d<float, access::sample> camTex [[texture(0)]],
    texture2d<float, access::sample> matteTex [[texture(1)]],
    texture2d<float, access::sample> backdropTex [[texture(2)]],
    texture2d<float, access::write> outTex [[texture(3)]],
    constant PhotoboothBackdropCompositeUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint outW = outTex.get_width();
    uint outH = outTex.get_height();
    if (gid.x >= outW || gid.y >= outH) {
        return;
    }

    constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 outUV = (float2(gid) + 0.5f) / float2(float(max(outW, 1u)), float(max(outH, 1u)));
    float2 camUV = outUV * u.camAspectUV.xy + u.camAspectUV.zw;
    float2 bgUV  = outUV * u.bgAspectUV.xy + u.bgAspectUV.zw;

    float3 fg = camTex.sample(linearClamp, camUV).rgb;
    float3 bg = backdropTex.sample(linearClamp, bgUV).rgb;
    float rawAlpha = matteTex.sample(linearClamp, camUV).r;

    float3 outRGB;
    if (rawAlpha >= 0.985f) {
        outRGB = fg;
    } else if (rawAlpha <= 0.015f) {
        outRGB = bg;
    } else {
        // Compute local matte gradient to sample clean foreground 2.5px inward
        float2 mTexel = float2(1.0f / float(max(matteTex.get_width(), 1u)),
                               1.0f / float(max(matteTex.get_height(), 1u)));
        float gx = matteTex.sample(linearClamp, camUV + float2(mTexel.x, 0.0f)).r
                 - matteTex.sample(linearClamp, camUV - float2(mTexel.x, 0.0f)).r;
        float gy = matteTex.sample(linearClamp, camUV + float2(0.0f, mTexel.y)).r
                 - matteTex.sample(linearClamp, camUV - float2(0.0f, mTexel.y)).r;
        float2 grad = float2(gx, gy);
        float gradLen = length(grad);
        float2 inwardDir = (gradLen > 0.004f) ? (grad / gradLen) : float2(0.0f, 0.0f);

        float2 cTexel = float2(1.0f / float(max(camTex.get_width(), 1u)),
                               1.0f / float(max(camTex.get_height(), 1u)));
        float2 innerUV1 = clamp(camUV + inwardDir * cTexel * 3.0f, float2(0.001f), float2(0.999f));
        float2 innerUV2 = clamp(camUV + inwardDir * cTexel * 6.0f, float2(0.001f), float2(0.999f));
        float3 fgInner = mix(camTex.sample(linearClamp, innerUV1).rgb,
                             camTex.sample(linearClamp, innerUV2).rgb, 0.45f);

        // Soft backdrop neighborhood sample for natural studio light wrap
        float2 bStep = float2(0.012f, 0.012f);
        float3 bgSoft = (bg
            + backdropTex.sample(linearClamp, bgUV + float2( bStep.x, 0.0f)).rgb
            + backdropTex.sample(linearClamp, bgUV + float2(-bStep.x, 0.0f)).rgb
            + backdropTex.sample(linearClamp, bgUV + float2(0.0f,  bStep.y)).rgb
            + backdropTex.sample(linearClamp, bgUV + float2(0.0f, -bStep.y)).rgb) * 0.2f;

        outRGB = compositeStudioPixel(fg, fgInner, bg, bgSoft, rawAlpha, u.lightWrapParams, u.edgeParams);
    }

    outTex.write(float4(saturate(outRGB), 1.0f), gid);
}

// Helper: BT.709 BiPlanar YCbCr -> sRGB
static inline float3 sampleYUVPixel(
    texture2d<float, access::sample> yTex,
    texture2d<float, access::sample> uvTex,
    sampler s,
    float2 uv,
    bool isVideoRange
) {
    float y  = yTex.sample(s, uv).r;
    float2 cbcr = uvTex.sample(s, uv).rg - float2(0.5f, 0.5f);
    if (isVideoRange) {
        y = (y - (16.0f / 255.0f)) * (255.0f / 219.0f);
        cbcr *= (255.0f / 224.0f);
    }
    float r = y + 1.5748f * cbcr.y;
    float g = y - 0.1873f * cbcr.x - 0.4681f * cbcr.y;
    float b = y + 1.8556f * cbcr.x;
    return saturate(float3(r, g, b));
}

// MARK: - Kernel 2B: Real-Time Zero-Copy BiPlanar YUV Studio Backdrop Composite
kernel void photobooth_backdrop_composite_yuv(
    texture2d<float, access::sample> yTex [[texture(0)]],
    texture2d<float, access::sample> uvTex [[texture(1)]],
    texture2d<float, access::sample> matteTex [[texture(2)]],
    texture2d<float, access::sample> backdropTex [[texture(3)]],
    texture2d<float, access::write> outTex [[texture(4)]],
    constant PhotoboothBackdropCompositeUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint outW = outTex.get_width();
    uint outH = outTex.get_height();
    if (gid.x >= outW || gid.y >= outH) {
        return;
    }

    constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 outUV = (float2(gid) + 0.5f) / float2(float(max(outW, 1u)), float(max(outH, 1u)));
    float2 camUV = outUV * u.camAspectUV.xy + u.camAspectUV.zw;
    float2 bgUV  = outUV * u.bgAspectUV.xy + u.bgAspectUV.zw;
    bool isVideoRange = (u.edgeParams.w > 0.5f);

    float3 fg = sampleYUVPixel(yTex, uvTex, linearClamp, camUV, isVideoRange);
    float3 bg = backdropTex.sample(linearClamp, bgUV).rgb;
    float rawAlpha = matteTex.sample(linearClamp, camUV).r;

    float3 outRGB;
    if (rawAlpha >= 0.985f) {
        outRGB = fg;
    } else if (rawAlpha <= 0.015f) {
        outRGB = bg;
    } else {
        float2 mTexel = float2(1.0f / float(max(matteTex.get_width(), 1u)),
                               1.0f / float(max(matteTex.get_height(), 1u)));
        float gx = matteTex.sample(linearClamp, camUV + float2(mTexel.x, 0.0f)).r
                 - matteTex.sample(linearClamp, camUV - float2(mTexel.x, 0.0f)).r;
        float gy = matteTex.sample(linearClamp, camUV + float2(0.0f, mTexel.y)).r
                 - matteTex.sample(linearClamp, camUV - float2(0.0f, mTexel.y)).r;
        float2 grad = float2(gx, gy);
        float gradLen = length(grad);
        float2 inwardDir = (gradLen > 0.004f) ? (grad / gradLen) : float2(0.0f, 0.0f);

        float2 cTexel = float2(1.0f / float(max(yTex.get_width(), 1u)),
                               1.0f / float(max(yTex.get_height(), 1u)));
        float2 innerUV1 = clamp(camUV + inwardDir * cTexel * 3.0f, float2(0.001f), float2(0.999f));
        float2 innerUV2 = clamp(camUV + inwardDir * cTexel * 6.0f, float2(0.001f), float2(0.999f));
        float3 fgInner = mix(sampleYUVPixel(yTex, uvTex, linearClamp, innerUV1, isVideoRange),
                             sampleYUVPixel(yTex, uvTex, linearClamp, innerUV2, isVideoRange), 0.45f);

        float2 bStep = float2(0.012f, 0.012f);
        float3 bgSoft = (bg
            + backdropTex.sample(linearClamp, bgUV + float2( bStep.x, 0.0f)).rgb
            + backdropTex.sample(linearClamp, bgUV + float2(-bStep.x, 0.0f)).rgb
            + backdropTex.sample(linearClamp, bgUV + float2(0.0f,  bStep.y)).rgb
            + backdropTex.sample(linearClamp, bgUV + float2(0.0f, -bStep.y)).rgb) * 0.2f;

        outRGB = compositeStudioPixel(fg, fgInner, bg, bgSoft, rawAlpha, u.lightWrapParams, u.edgeParams);
    }

    outTex.write(float4(saturate(outRGB), 1.0f), gid);
}
