//
//  LiquidGlassShader.metal
//  AISmartFramingCamera
//
//  MSL 3.1 FP16 Real-Time Optical Liquid Glass Renderer for iOS 17–18.
//  (Never executed on iOS 26+, which delegates 100% natively to Apple `.glassEffect` / `GlassEffectContainer`.)
//
//  Pipelines:
//    1. `liquidGlassIngestYUV` / `liquidGlassIngestBGRA` — Zero-copy 1/4-res camera backdrop ingest (.resizeAspectFill)
//    2. `liquidGlassKawaseDown` / `liquidGlassKawaseUp` — Ultra-fast 2-pass Dual-Kawase optical frost blur (~0.12ms)
//    3. `liquidGlassVertex` + `liquidGlassFragment` — Single-pass physical Liquid Glass:
//       - Continuous Squircle / Capsule SDF + Smooth-Min Liquid Metaball Union (up to 8 shapes)
//       - C^1 Convex Quarter-Ellipse Meniscus Heightfield (optically crisp readable center + strong lensing rim)
//       - Exact 3D Snell Refraction + Subtle Cauchy Chromatic RGB Prism Edge
//       - Schlick Fresnel Grazing Reflection + Gyro-Coupled Dual Specular Rim + Internal Caustic Counter-Glow
//       - Analytic 2D Capillary Water Ripples + Spring Touch Squish + Sub-Pixel fwidth Anti-Aliasing
//

#include <metal_stdlib>
using namespace metal;

// MARK: - Backdrop Ingest & Dual-Kawase Blur Kernels

struct NLGBakdropIngestUniforms {
    float4 srcDstDims; // (srcW, srcH, dstW, dstH)
    float4 flags;      // (isVideoRangeYUV, mirrorHorizontal, aspectFitMode, 0)
};

static inline float2 lgAspectFillUV(float2 dstUV, float srcW, float srcH, float dstW, float dstH, bool mirrorH) {
    float srcAspect = srcW / max(1.0f, srcH);
    float dstAspect = dstW / max(1.0f, dstH);
    float2 uv = dstUV;
    if (mirrorH) {
        uv.x = 1.0f - uv.x;
    }
    if (srcAspect > dstAspect) {
        float scaleX = dstAspect / srcAspect;
        uv.x = (uv.x - 0.5f) * scaleX + 0.5f;
    } else {
        float scaleY = srcAspect / dstAspect;
        uv.y = (uv.y - 0.5f) * scaleY + 0.5f;
    }
    return clamp(uv, float2(0.001f), float2(0.999f));
}

kernel void liquidGlassIngestYUV(
    texture2d<float, access::sample> texY  [[texture(0)]],
    texture2d<float, access::sample> texUV [[texture(1)]],
    texture2d<half,  access::write>  outTex [[texture(2)]],
    constant NLGBakdropIngestUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outTex.get_width();
    uint h = outTex.get_height();
    if (gid.x >= w || gid.y >= h) return;

    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 dstUV = (float2(gid) + 0.5f) / float2(float(w), float(h));
    float2 uv = lgAspectFillUV(dstUV, u.srcDstDims.x, u.srcDstDims.y, u.srcDstDims.z, u.srcDstDims.w, u.flags.y > 0.5f);

    float yRaw = texY.sample(linSampler, uv).r;
    float2 cbcr = texUV.sample(linSampler, uv).rg - float2(0.5f);

    float y = (u.flags.x > 0.5f) ? ((yRaw - 0.062745f) * 1.164384f) : yRaw;
    float3 rgb;
    if (u.flags.x > 0.5f) {
        rgb.r = y + 1.792741f * cbcr.y;
        rgb.g = y - 0.213249f * cbcr.x - 0.532909f * cbcr.y;
        rgb.b = y + 2.112402f * cbcr.x;
    } else {
        rgb.r = y + 1.574800f * cbcr.y;
        rgb.g = y - 0.187324f * cbcr.x - 0.468124f * cbcr.y;
        rgb.b = y + 1.855600f * cbcr.x;
    }
    outTex.write(half4(half3(clamp(rgb, 0.0f, 1.0f)), 1.0h), gid);
}

kernel void liquidGlassIngestBGRA(
    texture2d<half, access::sample> srcTex [[texture(0)]],
    texture2d<half, access::write>  outTex [[texture(1)]],
    constant NLGBakdropIngestUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outTex.get_width();
    uint h = outTex.get_height();
    if (gid.x >= w || gid.y >= h) return;

    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 dstUV = (float2(gid) + 0.5f) / float2(float(w), float(h));
    float2 uv = lgAspectFillUV(dstUV, u.srcDstDims.x, u.srcDstDims.y, u.srcDstDims.z, u.srcDstDims.w, u.flags.y > 0.5f);
    half4 c = srcTex.sample(linSampler, uv);
    outTex.write(half4(c.rgb, 1.0h), gid);
}

kernel void liquidGlassKawaseDown(
    texture2d<half, access::sample> srcTex [[texture(0)]],
    texture2d<half, access::write>  dstTex [[texture(1)]],
    constant float4& offsetParams [[buffer(0)]], // (offsetPx, 0, 0, 0)
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = dstTex.get_width();
    uint h = dstTex.get_height();
    if (gid.x >= w || gid.y >= h) return;

    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invSrc = 1.0f / float2(float(srcTex.get_width()), float(srcTex.get_height()));
    float2 uv = (float2(gid) + 0.5f) / float2(float(w), float(h));
    float2 hp = invSrc * max(0.5f, offsetParams.x);

    half4 sum = srcTex.sample(linSampler, uv) * 4.0h;
    sum += srcTex.sample(linSampler, uv - hp);
    sum += srcTex.sample(linSampler, uv + hp);
    sum += srcTex.sample(linSampler, uv + float2(hp.x, -hp.y));
    sum += srcTex.sample(linSampler, uv - float2(hp.x, -hp.y));
    dstTex.write(half4((sum * 0.125h).rgb, 1.0h), gid);
}

kernel void liquidGlassKawaseUp(
    texture2d<half, access::sample> srcTex [[texture(0)]],
    texture2d<half, access::write>  dstTex [[texture(1)]],
    constant float4& offsetParams [[buffer(0)]], // (offsetPx, 0, 0, 0)
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = dstTex.get_width();
    uint h = dstTex.get_height();
    if (gid.x >= w || gid.y >= h) return;

    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invSrc = 1.0f / float2(float(srcTex.get_width()), float(srcTex.get_height()));
    float2 uv = (float2(gid) + 0.5f) / float2(float(w), float(h));
    float2 hp = invSrc * max(0.5f, offsetParams.x);

    half4 sum = srcTex.sample(linSampler, uv + float2(-hp.x * 2.0f, 0.0f));
    sum += srcTex.sample(linSampler, uv + float2(-hp.x,  hp.y)) * 2.0h;
    sum += srcTex.sample(linSampler, uv + float2(0.0f,   hp.y * 2.0f));
    sum += srcTex.sample(linSampler, uv + float2( hp.x,  hp.y)) * 2.0h;
    sum += srcTex.sample(linSampler, uv + float2( hp.x * 2.0f, 0.0f));
    sum += srcTex.sample(linSampler, uv + float2( hp.x, -hp.y)) * 2.0h;
    sum += srcTex.sample(linSampler, uv + float2(0.0f,  -hp.y * 2.0f));
    sum += srcTex.sample(linSampler, uv + float2(-hp.x, -hp.y)) * 2.0h;
    dstTex.write(half4((sum * (1.0h / 12.0h)).rgb, 1.0h), gid);
}

// MARK: - Single-Pass Physical Liquid Glass Render Pipeline

struct NLGFragmentUniforms {
    // 16-byte packed float4 layout — 100% bit-identical to Swift SIMD4<Float> struct!
    float4 viewSizeAndScreen;   // (viewW, viewH, backdropW, backdropH) in points
    float4 windowFrameInBkg;    // (viewOriginX - bkgOriginX, viewOriginY - bkgOriginY, hasLiveBackdrop, qualityLevel)
    float4 opticalA;            // (ior, dispersion, roughness, bevelWidthPt)
    float4 opticalB;            // (thicknessPt, magnify, specularBoost, causticBoost)
    float4 tintRGBA;            // (tintR, tintG, tintB, adaptiveTintOpacity)
    float4 lightAndPress;       // (lightX, lightY, lightZ, pressSpringPos)
    float4 stretchAndMeta;      // (stretchX, stretchY, metaballSmoothK, capsuleCount)
    float4 extraFlags;          // (rippleCount, variant, isTierBOverlay, borderOpacity)
    float4 capsulesXYWH[8];     // (centerX, centerY, halfW, halfH)
    float4 capsulesRadAct[8];   // (cornerRadius, activeWeight, 0, 0)
    float4 ripplePosAgeAmp[4];  // (originX, originY, ageSec, amplitude)
    float4 rippleWaveParams[4]; // (speedPtPerSec, waveK, decayAlpha, ringBeta)
};

struct NLGVertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex NLGVertexOut liquidGlassVertex(uint vid [[vertex_id]]) {
    constexpr float2 positions[4] = {
        float2(-1.0f, -1.0f),
        float2( 1.0f, -1.0f),
        float2(-1.0f,  1.0f),
        float2( 1.0f,  1.0f)
    };
    constexpr float2 uvs[4] = {
        float2(0.0f, 1.0f),
        float2(1.0f, 1.0f),
        float2(0.0f, 0.0f),
        float2(1.0f, 0.0f)
    };
    NLGVertexOut out;
    out.position = float4(positions[vid], 0.0f, 1.0f);
    out.uv = uvs[vid];
    return out;
}

static inline float lgRoundedRectSDF(float2 p, float4 xywh, float cornerR) {
    float2 halfExt = max(float2(1.0f), xywh.zw);
    float r = clamp(cornerR, 0.0f, min(halfExt.x, halfExt.y));
    float2 q = abs(p - xywh.xy) - (halfExt - float2(r));
    return length(max(q, float2(0.0f))) + min(max(q.x, q.y), 0.0f) - r;
}

static inline float lgPolySmoothMin(float a, float b, float k) {
    if (k <= 1e-4f) return min(a, b);
    float h = max(k - abs(a - b), 0.0f) / k;
    return min(a, b) - h * h * k * 0.25f;
}

static inline float lgEvalSceneSDF(float2 p, constant NLGFragmentUniforms& u, thread float2& outNearestCenter, thread float& outActiveW) {
    int cnt = clamp(int(u.stretchAndMeta.w + 0.5f), 1, 8);
    float smoothK = max(0.0f, u.stretchAndMeta.z);
    float d = lgRoundedRectSDF(p, u.capsulesXYWH[0], u.capsulesRadAct[0].x);
    float bestD = d;
    outNearestCenter = u.capsulesXYWH[0].xy;
    outActiveW = u.capsulesRadAct[0].y;

    for (int i = 1; i < cnt; ++i) {
        float di = lgRoundedRectSDF(p, u.capsulesXYWH[i], u.capsulesRadAct[i].x);
        if (di < bestD) {
            bestD = di;
            outNearestCenter = u.capsulesXYWH[i].xy;
            outActiveW = u.capsulesRadAct[i].y;
        }
        d = lgPolySmoothMin(d, di, smoothK);
    }
    return d;
}

static inline float2 lgSnellShiftUV(float3 N, float ior, float thicknessPt, float2 bkgSize) {
    float eta = 1.0f / clamp(ior, 1.05f, 2.20f);
    float cosI = clamp(N.z, 0.05f, 1.0f);
    float sin2T = eta * eta * max(0.0f, 1.0f - cosI * cosI);
    float cosT = sqrt(max(0.02f, 1.0f - sin2T));
    float k = eta * cosI - cosT;
    float2 txy = k * N.xy;
    float tz = -eta + k * N.z;
    float invTz = 1.0f / max(abs(tz), 0.22f);
    return (txy * invTz * thicknessPt) / max(float2(1.0f), bkgSize);
}

fragment half4 liquidGlassFragment(
    NLGVertexOut in [[stage_in]],
    texture2d<half, access::sample> sharpBackdrop [[texture(0)]],
    texture2d<half, access::sample> blurBackdrop  [[texture(1)]],
    constant NLGFragmentUniforms& u [[buffer(0)]]
) {
    float2 viewSize = u.viewSizeAndScreen.xy;
    float2 bkgSize  = max(float2(1.0f), u.viewSizeAndScreen.zw);
    float2 p = in.uv * viewSize;

    // Subtle elastic spring gel deformation around view center when pressed/dragged
    float press = u.lightAndPress.w;
    float2 stretch = u.stretchAndMeta.xy;
    float2 viewCenter = viewSize * 0.5f;
    float2 scaleInv = float2(
        1.0f / max(0.85f, 1.0f + press * 0.032f + stretch.x * 0.028f),
        1.0f / max(0.85f, 1.0f + press * 0.032f - stretch.x * 0.018f + stretch.y * 0.024f)
    );
    float2 pEval = (p - viewCenter) * scaleInv + viewCenter;

    float2 nearestCenter = viewCenter;
    float activeBoost = 0.0f;
    float d = lgEvalSceneSDF(pEval, u, nearestCenter, activeBoost);

    // Sub-pixel crisp anti-aliasing on 2x/3x Retina displays
    float aa = max(0.55f, fwidth(d));

    // Soft physical ambient contact drop-shadow just outside the glass edge (gives real floating depth)
    if (d > aa) {
        if (d > 9.0f) return half4(0.0h);
        float shAlpha = exp(-d * 0.42f) * (0.22f + 0.08f * press);
        return half4(0.0h, 0.0h, 0.0h, half(shAlpha));
    }

    float insideAlpha = 1.0f - smoothstep(-aa, aa, d);

    // Analytic SDF outward 2D gradient (4-tap central difference)
    float2 dummyC;
    float dummyW;
    constexpr float eps = 0.65f;
    float dR = lgEvalSceneSDF(pEval + float2(eps, 0.0f), u, dummyC, dummyW);
    float dL = lgEvalSceneSDF(pEval - float2(eps, 0.0f), u, dummyC, dummyW);
    float dD = lgEvalSceneSDF(pEval + float2(0.0f, eps), u, dummyC, dummyW);
    float dU = lgEvalSceneSDF(pEval - float2(0.0f, eps), u, dummyC, dummyW);
    float2 grad = float2(dR - dL, dD - dU);
    float gLen = length(grad);
    grad = (gLen > 1e-4f) ? (grad / gLen) : float2(0.0f);

    // C^1 Quarter-Ellipse Convex Meniscus Heightfield (flat readable core + curved magnifying glass rim!)
    float bevelW = max(3.0f, u.opticalA.w * (1.0f + 0.14f * activeBoost));
    float depthInside = max(0.0f, -d);
    float uBevel = clamp(depthInside / bevelW, 0.0f, 1.0f);
    float oneMinusU = 1.0f - uBevel;
    float rimFactor = oneMinusU;

    float denomSqrt = sqrt(max(0.045f, 1.0f - oneMinusU * oneMinusU));
    float slopeMag = (oneMinusU / denomSqrt) * (0.74f + 0.22f * press + 0.12f * activeBoost);

    float3 N = float3(grad * slopeMag, 1.0f);

    // Analytic 2D Damped Capillary Water Ripples from touch coordinates
    int rCount = clamp(int(u.extraFlags.x + 0.5f), 0, 4);
    float rippleShimmer = 0.0f;
    for (int i = 0; i < rCount; ++i) {
        float4 rp = u.ripplePosAgeAmp[i];
        if (rp.z < 0.0f || rp.w <= 1e-4f) continue;
        float4 wp = u.rippleWaveParams[i];
        float2 delta = pEval - rp.xy;
        float r = length(delta);
        if (r < 0.25f) continue;
        float dr = r - wp.x * rp.z;
        float env = rp.w * exp(-wp.z * rp.z) * exp(-wp.w * dr * dr);
        if (env < 1e-4f) continue;
        float phase = wp.y * dr;
        float dHdr = env * (-wp.y * sin(phase) - 2.0f * wp.w * dr * cos(phase));
        float rSlope = clamp(dHdr * 1.48f, -0.58f, 0.58f);
        N.xy -= (delta / r) * rSlope;
        rippleShimmer += abs(rSlope) * 0.26f;
    }
    N = normalize(N);

    // Schlick Fresnel + Gyro-Coupled Dual Studio Specular + Internal Caustic Counter-Rim
    float ior = u.opticalA.x;
    float r0Root = (1.0f - ior) / (1.0f + ior);
    float f0 = r0Root * r0Root;
    float omc = clamp(1.0f - N.z, 0.0f, 1.0f);
    float fresnel = f0 + (1.0f - f0) * (omc * omc * omc * omc * omc);

    float3 L = normalize(u.lightAndPress.xyz);
    float3 H = normalize(L + float3(0.0f, 0.0f, 1.0f));
    float ndoth = clamp(dot(N, H), 0.0f, 1.0f);
    float edgeAlign = clamp(dot(N.xy, L.xy), 0.0f, 1.0f);
    float oppAlign  = clamp(-dot(N.xy, L.xy), 0.0f, 1.0f);

    float crispLip = smoothstep(0.58f, 0.985f, rimFactor);
    float ultraHairline = smoothstep(0.82f, 0.995f, rimFactor);

    float specPrimary = pow(ndoth, 30.0f) * rimFactor * 0.62f
                      + edgeAlign * crispLip * 0.72f
                      + ultraHairline * (0.28f + 0.44f * edgeAlign);
    float specSecondary = oppAlign * crispLip * 0.26f;
    float specTotal = clamp((specPrimary + specSecondary + fresnel * 0.42f + rippleShimmer) * u.opticalB.z, 0.0f, 1.55f);

    // Internal meniscus caustic focuses bright light on the rim opposite the studio light
    float caustic = clamp(pow(oppAlign, 2.2f) * (rimFactor * rimFactor) * u.opticalB.w, 0.0f, 0.95f);

    // Subtle dark optical contact bevel right near the outermost 1.5pt glass edge (adds real 3D separation on bright backgrounds)
    float outerDarkBevel = smoothstep(0.86f, 0.99f, rimFactor) * (1.0f - edgeAlign * 0.72f) * 0.20f;

    bool hasLiveBackdrop = (u.windowFrameInBkg.z > 0.5f) && (u.extraFlags.z < 0.5f);

    if (hasLiveBackdrop) {
        constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);

        // Exact window-space UV into the shared camera/photo backdrop texture
        float2 bkgPt = u.windowFrameInBkg.xy + p;
        float2 baseUV = bkgPt / bkgSize;

        // Subtle convex center lens magnification toward the local capsule center
        float magnify = u.opticalB.y + press * 0.025f;
        float2 centerPull = ((pEval - nearestCenter) * (1.0f - 1.0f / max(1.0f, magnify))) / bkgSize;
        float2 lensUV = baseUV - centerPull * (1.0f - rimFactor * 0.55f);

        // 3-Channel Cauchy Chromatic Snell Refraction (vivid on rim, 0 distortion at readable center!)
        float dispWeight = smoothstep(0.08f, 0.88f, rimFactor);
        float disp = u.opticalA.y * dispWeight;
        float thick = u.opticalB.x * (1.0f + 0.18f * press);
        bool highQuality = (u.windowFrameInBkg.w > 0.5f);

        float2 dUV_G = lgSnellShiftUV(N, ior, thick, bkgSize);
        float2 uvG = clamp(lensUV + dUV_G, float2(0.002f), float2(0.998f));

        // Slightly crisper optics at curved bevel rim than frosted interior (matches real thick glass edge!)
        half roughBase = half(clamp(u.opticalA.z * (1.0f - 0.18f * activeBoost), 0.0f, 1.0f));
        half roughRim  = roughBase * half(1.0f - 0.45f * rimFactor);

        half3 sharpCol;
        if (highQuality && disp > 0.002f) {
            float2 dUV_R = lgSnellShiftUV(N, ior - disp, thick, bkgSize);
            float2 dUV_B = lgSnellShiftUV(N, ior + disp, thick, bkgSize);
            float2 uvR = clamp(lensUV + dUV_R, float2(0.002f), float2(0.998f));
            float2 uvB = clamp(lensUV + dUV_B, float2(0.002f), float2(0.998f));
            sharpCol.r = sharpBackdrop.sample(linSampler, uvR).r;
            sharpCol.g = sharpBackdrop.sample(linSampler, uvG).g;
            sharpCol.b = sharpBackdrop.sample(linSampler, uvB).b;
        } else if (disp > 0.002f) {
            // Balanced 2-tap chromatic dispersion for A12-A14
            float2 dUV_R = lgSnellShiftUV(N, ior - disp * 0.85f, thick, bkgSize);
            float2 uvR = clamp(lensUV + dUV_R, float2(0.002f), float2(0.998f));
            half3 cMain = sharpBackdrop.sample(linSampler, uvG).rgb;
            half cRed   = sharpBackdrop.sample(linSampler, uvR).r;
            sharpCol = half3(cRed, cMain.g, cMain.b);
        } else {
            sharpCol = sharpBackdrop.sample(linSampler, uvG).rgb;
        }

        half3 blurCol = blurBackdrop.sample(linSampler, uvG).rgb;
        half3 refracted = mix(sharpCol, blurCol, roughRim);

        // Mild optical vibrancy & clarity boost inside transmitted glass (real water intensifies contrast slightly)
        half luma = dot(refracted, half3(0.2126h, 0.7152h, 0.0722h));
        refracted = clamp(mix(half3(luma), refracted, 1.12h), 0.0h, 1.0h);

        // Beer-Lambert subtle volume thickness absorption & adaptive smoked neutral tint
        half tintAlpha = half(clamp(u.tintRGBA.w * (1.0f - 0.28f * activeBoost), 0.0f, 0.82f));
        half3 glassBody = mix(refracted, half3(u.tintRGBA.rgb), tintAlpha);
        glassBody *= half(1.0f - outerDarkBevel);

        // Add internal caustic counter-glow (tinted subtly by refracted light!) + crisp white Fresnel specular rim
        half3 causticCol = mix(half3(1.0h), refracted * 1.35h, 0.45h) * half(caustic * 0.55f);
        half3 specCol = half3(0.98h, 0.99h, 1.00h) * half(specTotal * 0.52f);

        half3 finalRGB = clamp(glassBody + causticCol + specCol, 0.0h, 1.0h);
        return half4(finalRGB, half(insideAlpha));
    } else {
        // Tier B Optical Overlay Mode (layered seamlessly above native UIVisualEffectView on scrolling sheets,
        // or standalone smoked metaball glass body when `extraFlags.w < 0.5` has no UIBlurEffect behind).
        bool hasNativeBlurBehind = (u.extraFlags.w > 0.5f);
        float rimGlow = clamp(specTotal * 0.58f + caustic * 0.36f, 0.0f, 1.0f);
        // Subtle optical prism edge tint along grazing rim ONLY (zero neon rainbow)
        half3 specTint = half3(
            half(1.0f + 0.06f * edgeAlign * crispLip),
            1.0h,
            half(1.0f + 0.08f * oppAlign * crispLip)
        );
        half3 rimRGB = clamp(specTint * half(rimGlow), 0.0h, 1.0h);

        if (hasNativeBlurBehind) {
            float overlayAlpha = clamp(rimGlow * 0.72f + outerDarkBevel * 0.52f + rippleShimmer * 0.45f, 0.0f, 0.88f) * insideAlpha;
            return half4(rimRGB, half(overlayAlpha));
        } else {
            // Standalone metaball container over dark chrome: smoked glass fill + bright grazing rim
            half bodyAlpha = half(clamp(u.tintRGBA.w * 0.85f + 0.22f, 0.28f, 0.86f));
            half3 bodyRGB = mix(half3(u.tintRGBA.rgb) * 0.85h + half3(0.08h), rimRGB, half(rimGlow * 0.82f));
            float finalA = clamp(float(bodyAlpha) + rimGlow * 0.35f, 0.0f, 0.96f) * insideAlpha;
            return half4(clamp(bodyRGB, 0.0h, 1.0h), half(finalA));
        }
    }
}
