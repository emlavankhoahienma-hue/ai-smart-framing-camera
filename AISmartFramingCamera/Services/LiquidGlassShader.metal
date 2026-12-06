//
//  LiquidGlassShader.metal
//  AISmartFramingCamera
//
//  MSL 3.1 FP16 Apple-Calibrated Liquid Glass Optical Engine for iOS 17–18 (v2 Precision Rebuild).
//  (Never executed on iOS 26+, which delegates 100% natively to Apple `.glassEffect` / `GlassEffectContainer`.)
//
//  Pipelines:
//    1. `liquidGlassIngestYUV` / `liquidGlassIngestBGRA` — Half-Retina crisp live camera/photo backdrop ingest
//    2. `liquidGlassKawaseDown` / `liquidGlassKawaseUp` — Ultra-fast 2-pass Dual-Kawase optical frost blur
//    3. `liquidGlassVertex` + `liquidGlassFragment` — Single-pass physical Liquid Glass with:
//       - Continuous Capsule/Squircle SDF + Smooth-Min Liquid Metaball Union (`smin`, up to 8 shapes)
//       - C^2 Apple Superellipse Meniscus Dome h(u) = (1 - (1 - u)^4)^(1/4)
//       - Exact 3D Snell Refraction + Real Physical Cauchy RGB Chromatic Prism along curved high-contrast rims
//       - Razor-Thin (~0.78pt) Absolute-Point Directional Specular Catchlight Lip (ZERO chunky 360° outline!)
//       - Hairline 0.45pt Dark Total-Internal-Reflection Edge + Unclipped Soft Floating Ambient Shadow
//       - Analytic 2D Capillary Water Ripples + Spring Gel Squish + Native 3x Sub-Pixel Anti-Aliasing
//    4. `[[ stitchable ]] liquidGlassTabLens` — 120 FPS SwiftUI `.layerEffect` Crystal Magnifying Sliding Lens
//       for the `ẢNH | PRO | VIDEO` mode switcher (real convex letter magnification, meniscus bending, subtle prism)
//

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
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
    float4 viewSizeAndScreen;   // (canvasW, canvasH, backdropW, backdropH) in points
    float4 windowFrameInBkg;    // (canvasOriginX - bkgOriginX, canvasOriginY - bkgOriginY, hasLiveBackdrop, qualityLevel)
    float4 opticalA;            // (ior, dispersion, roughness, bevelWidthPt)
    float4 opticalB;            // (thicknessPt, magnify, specularBoost, causticBoost)
    float4 tintRGBA;            // (tintR, tintG, tintB, baseTintOpacity)
    float4 lightAndPress;       // (lightX, lightY, lightZ, pressSpringPos)
    float4 stretchAndMeta;      // (stretchX, stretchY, metaballSmoothK, capsuleCount)
    float4 extraFlags;          // (rippleCount, variant, isTierBOverlay, hasNativeBlurBehind)
    float4 capsulesXYWH[8];     // (centerX, centerY, halfW, halfH) in canvas points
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

    // Subtle elastic spring gel deformation around canvas center when pressed/dragged
    float press = u.lightAndPress.w;
    float2 stretch = u.stretchAndMeta.xy;
    float2 viewCenter = viewSize * 0.5f;
    float2 scaleInv = float2(
        1.0f / max(0.85f, 1.0f + press * 0.028f + stretch.x * 0.024f),
        1.0f / max(0.85f, 1.0f + press * 0.028f - stretch.x * 0.015f + stretch.y * 0.020f)
    );
    float2 pEval = (p - viewCenter) * scaleInv + viewCenter;

    float2 nearestCenter = viewCenter;
    float activeBoost = 0.0f;
    float d = lgEvalSceneSDF(pEval, u, nearestCenter, activeBoost);

    // Native 3x Retina crisp sub-pixel anti-aliasing
    float aa = clamp(fwidth(d), 0.28f, 0.65f);

    // Unclipped soft floating ambient drop-shadow strictly outside glass boundary (slightly offset down +1.5pt)
    if (d > aa) {
        if (d > 8.5f) return half4(0.0h);
        float2 dummyC;
        float dummyW;
        float dSh = lgEvalSceneSDF(pEval - float2(0.0f, 1.4f), u, dummyC, dummyW);
        float shDist = max(0.0f, dSh);
        float shAlpha = exp(-shDist * 0.52f) * (0.20f + 0.08f * press);
        return half4(0.0h, 0.0h, 0.0h, half(shAlpha));
    }

    float insideAlpha = 1.0f - smoothstep(-aa, aa, d);

    // Analytic SDF outward 2D gradient (4-tap central difference)
    float2 dummyC;
    float dummyW;
    constexpr float eps = 0.45f;
    float dR = lgEvalSceneSDF(pEval + float2(eps, 0.0f), u, dummyC, dummyW);
    float dL = lgEvalSceneSDF(pEval - float2(eps, 0.0f), u, dummyC, dummyW);
    float dD = lgEvalSceneSDF(pEval + float2(0.0f, eps), u, dummyC, dummyW);
    float dU = lgEvalSceneSDF(pEval - float2(0.0f, eps), u, dummyC, dummyW);
    float2 grad = float2(dR - dL, dD - dU);
    float gLen = length(grad);
    grad = (gLen > 1e-4f) ? (grad / gLen) : float2(0.0f);

    // C^2 Apple Superellipse Meniscus Profile h(u) = (1 - (1 - u)^4)^(1/4):
    //   Zero center distortion over text/icons + strong smooth refractive curving along outer bevel.
    float bevelW = max(3.5f, u.opticalA.w * (1.0f + 0.12f * activeBoost));
    float edgePt = max(0.0f, -d);
    float uBevel = clamp(edgePt / bevelW, 0.0f, 1.0f);
    float t = 1.0f - uBevel;
    float t2 = t * t;
    float t3 = t2 * t;
    float t4 = t2 * t2;
    float rimFactor = t;

    float slopeMag = (t3 / pow(max(0.055f, 1.0f - t4), 0.72f)) * (0.92f + 0.24f * press + 0.14f * activeBoost);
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
        float rSlope = clamp(dHdr * 1.45f, -0.55f, 0.55f);
        N.xy -= (delta / r) * rSlope;
        rippleShimmer += abs(rSlope) * 0.24f;
    }
    N = normalize(N);

    // Schlick Fresnel Reflectance
    float ior = u.opticalA.x;
    float r0Root = (1.0f - ior) / (1.0f + ior);
    float f0 = r0Root * r0Root;
    float omc = clamp(1.0f - N.z, 0.0f, 1.0f);
    float fresnel = f0 + (1.0f - f0) * (omc * omc * omc * omc * omc);

    // Gyro-Coupled RAZOR-THIN (~0.78pt) Absolute-Point Directional Apple Specular Lip
    // (Strictly directional along top-left light & bottom-right bounce — ZERO chunky 360° white border!)
    float3 L = normalize(u.lightAndPress.xyz);
    float3 H = normalize(L + float3(0.0f, 0.0f, 1.0f));
    float ndoth = clamp(dot(N, H), 0.0f, 1.0f);

    float dirDot = dot(grad, L.xy);
    float primaryArc   = pow(clamp( dirDot, 0.0f, 1.0f), 1.85f);
    float secondaryArc = pow(clamp(-dirDot, 0.0f, 1.0f), 2.40f);

    // Measured in ABSOLUTE POINTS from d = 0 (always ~2 physical px at 3x Retina regardless of pill size!)
    float lipMask      = exp(-pow(edgePt / 0.78f, 1.85f));
    float shoulderMask = exp(-pow(edgePt / 2.50f, 1.55f));

    float specLip      = lipMask * (primaryArc * 0.72f + secondaryArc * 0.25f + 0.045f) * (1.0f + 0.20f * press);
    float specShoulder = shoulderMask * primaryArc * 0.14f;
    float specGlint    = pow(ndoth, 38.0f) * rimFactor * 0.22f;
    float specTotal    = clamp((specLip + specShoulder + specGlint + fresnel * 0.16f + rippleShimmer) * u.opticalB.z, 0.0f, 1.25f);

    // Internal meniscus caustic focuses bright transmitted light gently on the rim opposite the studio light
    float caustic = clamp(pow(secondaryArc, 1.15f) * (rimFactor * rimFactor) * u.opticalB.w, 0.0f, 0.75f);

    // Hairline 0.45pt dark Total-Internal-Reflection contact edge strictly on the shadow arc (gives real liquid depth)
    float outerDarkTIR = exp(-edgePt * 3.8f) * (1.0f - primaryArc * 0.85f) * 0.24f;

    bool hasLiveBackdrop = (u.windowFrameInBkg.z > 0.5f) && (u.extraFlags.z < 0.5f);
    int variant = int(u.extraFlags.y + 0.5f);

    if (hasLiveBackdrop) {
        constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);

        // Exact window-space UV into the half-Retina shared camera/photo backdrop texture
        float2 bkgPt = u.windowFrameInBkg.xy + p;
        float2 baseUV = bkgPt / bkgSize;

        // Smooth convex center lens magnification toward the local capsule center
        float magnify = u.opticalB.y + press * 0.030f;
        float2 centerPull = ((pEval - nearestCenter) * (1.0f - 1.0f / max(1.0f, magnify))) / bkgSize;
        float2 lensUV = baseUV - centerPull * (1.0f - rimFactor * 0.45f);

        // Real Physical 3-Channel Cauchy Chromatic Snell Refraction (vivid strictly along curved high-contrast rim!)
        float dispWeight = smoothstep(0.10f, 0.84f, rimFactor);
        float disp = u.opticalA.y * dispWeight;
        float thick = u.opticalB.x * (1.0f + 0.20f * press);
        bool highQuality = (u.windowFrameInBkg.w > 0.5f);

        float2 dUV_G = lgSnellShiftUV(N, ior, thick, bkgSize);
        float2 uvG = clamp(lensUV + dUV_G, float2(0.002f), float2(0.998f));

        // Crystal-sharp optics along curved meniscus rim, light optical frost in interior
        half roughBase = half(clamp(u.opticalA.z * (1.0f - 0.20f * activeBoost), 0.0f, 1.0f));
        half roughRim  = roughBase * half(1.0f - 0.72f * rimFactor);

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
            float2 dUV_R = lgSnellShiftUV(N, ior - disp * 0.88f, thick, bkgSize);
            float2 uvR = clamp(lensUV + dUV_R, float2(0.002f), float2(0.998f));
            half3 cMain = sharpBackdrop.sample(linSampler, uvG).rgb;
            half cRed   = sharpBackdrop.sample(linSampler, uvR).r;
            sharpCol = half3(cRed, cMain.g, cMain.b);
        } else {
            sharpCol = sharpBackdrop.sample(linSampler, uvG).rgb;
        }

        half3 blurCol = blurBackdrop.sample(linSampler, uvG).rgb;
        half3 refracted = mix(sharpCol, blurCol, roughRim);

        // Optical glass clarity & color vibrancy lift (real water intensifies contrast slightly instead of looking washed out)
        half luma = dot(refracted, half3(0.2126h, 0.7152h, 0.0722h));
        refracted = clamp(mix(half3(luma), refracted, 1.15h), 0.0h, 1.0h);

        // Calibrated low-smoke translucency (prevents muddy gray lozenges!) + per-pixel bright-sky protection for white text
        float rawTint = clamp(u.tintRGBA.w, 0.0f, 0.85f);
        float calibratedTint = (variant == 0)
            ? clamp(rawTint * 0.44f + 0.05f, 0.12f, 0.36f)
            : clamp(rawTint * 0.30f + 0.02f, 0.04f, 0.20f);
        float brightProtect = smoothstep(0.58f, 0.92f, float(luma)) * ((variant == 0) ? 0.18f : 0.14f);
        half tintAlpha = half(clamp((calibratedTint + brightProtect) * (1.0f - 0.22f * activeBoost), 0.03f, 0.56f));

        half3 glassBody = mix(refracted, half3(u.tintRGBA.rgb), tintAlpha);
        // Subtle glossy top-left interior dome reflection (pure optical glass depth, zero chalky fog)
        float2 normLocal = (pEval - nearestCenter) / max(float2(8.0f), viewSize * 0.5f);
        float domeSheen = clamp(dot(-normLocal, L.xy) * 0.5f + 0.5f, 0.0f, 1.0f);
        glassBody += half3(0.032h * half(domeSheen * domeSheen * (1.0f - rimFactor * 0.5f)));
        glassBody *= half(1.0f - outerDarkTIR);

        // Internal caustic counter-glow (subtly carries refracted color!) + razor-thin directional specular catchlight
        half3 causticCol = mix(half3(1.0h), refracted * 1.40h, 0.55h) * half(caustic * 0.44f);
        half3 specCol = half3(0.98h, 0.99h, 1.00h) * half(specTotal * 0.56f);

        half3 finalRGB = clamp(glassBody + causticCol + specCol, 0.0h, 1.0h);
        return half4(finalRGB, half(insideAlpha));
    } else {
        // Tier B Optical Mode (over system chrome or UIVisualEffectView on scrolling sheets):
        // Renders razor-thin ~0.78pt directional Apple glass lip + subtle dome gloss (NEVER a clunky thick border!)
        bool hasNativeBlurBehind = (u.extraFlags.w > 0.5f);
        float2 normLocal = (pEval - nearestCenter) / max(float2(8.0f), viewSize * 0.5f);
        float domeSheen = clamp(dot(-normLocal, L.xy) * 0.5f + 0.5f, 0.0f, 1.0f);

        float rimSpec = clamp(specLip * 0.72f + specShoulder * 0.35f + caustic * 0.22f + rippleShimmer * 0.50f, 0.0f, 0.92f);
        half3 rimRGB = half3(0.98h, 0.99h, 1.00h) * half(rimSpec);

        if (hasNativeBlurBehind) {
            float gloss = domeSheen * domeSheen * 0.045f;
            half3 outRGB = clamp(rimRGB + half3(gloss), 0.0h, 1.0h);
            float overlayAlpha = clamp(rimSpec * 0.68f + gloss + outerDarkTIR * 0.45f, 0.0f, 0.76f) * insideAlpha;
            return half4(outRGB, half(overlayAlpha));
        } else {
            // Standalone sleek dark smoked glass over #000000 chrome (Photo/Pro deck, Top bar)
            float baseFillA = clamp(0.11f + u.tintRGBA.w * 0.14f, 0.12f, 0.26f);
            half3 baseFill = half3(0.13h, 0.13h, 0.138h) + half3(0.055h * half(domeSheen * domeSheen));
            half3 combined = clamp(baseFill * half(1.0f - outerDarkTIR) + rimRGB * 0.78h, 0.0h, 1.0h);
            float outA = clamp(baseFillA + rimSpec * 0.54f, 0.0f, 0.92f) * insideAlpha;
            return half4(combined, half(outA));
        }
    }
}

// MARK: - 120 FPS SwiftUI [[stitchable]] Layer Effect: Crystal Magnifying Sliding Tab Bar Lens (`ẢNH | PRO | VIDEO`)

static inline float lgCapsuleSDF2D(float2 p, float2 center, float2 halfExt) {
    float2 he = max(float2(2.0f), halfExt);
    float r = min(he.x, he.y);
    float2 q = abs(p - center) - (he - float2(r));
    return length(max(q, float2(0.0f))) + min(max(q.x, q.y), 0.0f) - r;
}

/// Real-time Apple iOS 26 sliding Liquid Glass crystal droplet lens over the `ẢNH | PRO | VIDEO` mode bar.
/// Runs inside SwiftUI's native CoreAnimation render server at locked 60/120 FPS (zero CAMetalLayer, zero flicker!).
/// All coordinates are in SwiftUI logical points; `layer.sample(...)` and return value are premultiplied RGBA.
[[ stitchable ]] half4 liquidGlassTabLens(
    float2 position,
    SwiftUI::Layer layer,
    float2 viewSize,
    float2 lensCenter,
    float2 lensHalfSize,
    float activeLift,
    float2 lightDirXY
) {
    float lift = clamp(activeLift, 0.0f, 1.0f);
    float d = lgCapsuleSDF2D(position, lensCenter, lensHalfSize);

    // Crisp sub-pixel anti-aliasing in logical points (~1.2px at 3x Retina)
    constexpr float aa = 0.42f;

    // 1. Outside the crystal sliding droplet: pass through underlying track + subtle floating contact shadow
    if (d > aa) {
        half4 base = layer.sample(position);
        if (d < 8.5f) {
            float dSh = lgCapsuleSDF2D(position - float2(0.0f, 1.2f), lensCenter, lensHalfSize);
            float sh = exp(-max(0.0f, dSh) * 0.55f) * (0.20f + 0.16f * lift);
            // Premultiplied shadow darkening over track + subtle translucent shadow halo outside
            base.rgb *= half(1.0f - sh * 0.72f);
            base.a = max(base.a, half(sh * 0.55f));
        }
        return base;
    }

    float insideAlpha = 1.0f - smoothstep(-aa, aa, d);

    // 2. Analytic outward 2D SDF gradient of the crystal droplet
    constexpr float eps = 0.45f;
    float dR = lgCapsuleSDF2D(position + float2(eps, 0.0f), lensCenter, lensHalfSize);
    float dL = lgCapsuleSDF2D(position - float2(eps, 0.0f), lensCenter, lensHalfSize);
    float dD = lgCapsuleSDF2D(position + float2(0.0f, eps), lensCenter, lensHalfSize);
    float dU = lgCapsuleSDF2D(position - float2(0.0f, eps), lensCenter, lensHalfSize);
    float2 grad = float2(dR - dL, dD - dU);
    float gLen = length(grad);
    grad = (gLen > 1e-4f) ? (grad / gLen) : float2(0.0f);

    // 3. Apple C^2 Superellipse Meniscus Lens Profile
    float edgePt = max(0.0f, -d);
    float bevelW = mix(7.5f, 12.5f, lift);
    float u = clamp(edgePt / bevelW, 0.0f, 1.0f);
    float t = 1.0f - u;
    float t2 = t * t;
    float t3 = t2 * t;
    float t4 = t2 * t2;
    float slopeMag = (t3 / pow(max(0.07f, 1.0f - t4), 0.70f));

    // Convex optical magnification (1.06x resting -> 1.15x while gliding/dragging!) + curved edge bending
    float magnify = mix(1.055f, 1.155f, lift);
    float2 rel = position - lensCenter;
    float2 magShift = rel * (1.0f - 1.0f / magnify) * (1.0f - t * 0.35f);
    float2 bendShift = grad * slopeMag * mix(2.2f, 5.4f, lift);
    float2 samplePosG = clamp(position - magShift - bendShift, float2(0.5f), viewSize - float2(0.5f));

    // 4. Physical Cauchy RGB Chromatic Prism along the curved lens meniscus (only visible where bright letters cross the rim!)
    float dispPt = mix(0.45f, 1.85f, lift) * smoothstep(0.18f, 0.90f, t);
    float2 samplePosR = clamp(samplePosG + grad * dispPt, float2(0.5f), viewSize - float2(0.5f));
    float2 samplePosB = clamp(samplePosG - grad * dispPt, float2(0.5f), viewSize - float2(0.5f));

    half4 sR = layer.sample(samplePosR);
    half4 sG = layer.sample(samplePosG);
    half4 sB = layer.sample(samplePosB);

    // Premultiplied RGB combination from refracted layer (safe on both opaque track & transparent live-video overlay!)
    half refrA = clamp(max(sG.a, (sR.a + sG.a + sB.a) * 0.48h), 0.0h, 1.0h);
    half3 refrRGB = min(half3(sR.r, sG.g, sB.b), half3(refrA));

    // Brighten active refracted letters crisply inside the lens (matching Apple's crystal-clear magnifying loupe)
    refrRGB = min(half3(refrA), refrRGB * half(mix(1.12f, 1.24f, lift)));

    // 5. Luminous Crystal Liquid Glass Body Fill (subtle frosted glass at rest -> pure liquid crystal when lifted/dragging!)
    float2 lightDir = normalize(lightDirXY);
    float2 relNorm = rel / max(float2(6.0f), lensHalfSize);
    float domeSheen = clamp(dot(-relNorm, lightDir) * 0.5f + 0.5f, 0.0f, 1.0f);

    // Subtle translucent silver-white crystal body tint (premultiplied alpha safe!)
    float bodyTintA = mix(0.165f, 0.105f, lift);
    half3 bodyTintCol = half3(0.95h, 0.96h, 1.00h) * half(bodyTintA + domeSheen * domeSheen * mix(0.055f, 0.085f, lift));

    // 6. Razor-Thin (~0.78pt) Absolute-Point Directional Apple Specular Lip + 0.45pt Dark TIR Edge
    float dirDot = dot(grad, lightDir);
    float primaryArc   = pow(clamp( dirDot, 0.0f, 1.0f), 1.75f);
    float secondaryArc = pow(clamp(-dirDot, 0.0f, 1.0f), 2.25f);

    float lipMask      = exp(-pow(edgePt / 0.78f, 1.85f));
    float shoulderMask = exp(-pow(edgePt / 2.20f, 1.55f));
    float specLip      = lipMask * (primaryArc * 0.80f + secondaryArc * 0.30f + 0.06f) * mix(0.88f, 1.15f, lift);
    float specShoulder = shoulderMask * primaryArc * mix(0.12f, 0.22f, lift);
    float outerDarkTIR = exp(-edgePt * 3.8f) * (1.0f - primaryArc * 0.82f) * mix(0.18f, 0.28f, lift);

    // Compose premultiplied liquid crystal over refracted text
    half3 lensRGB = refrRGB * half(1.0f - outerDarkTIR) + bodyTintCol * half(1.0f - min(0.65f, float(refrA) * 0.45f));
    lensRGB += half3(0.98h, 0.99h, 1.00h) * half((specLip + specShoulder) * 0.68f);
    half lensA = clamp(max(refrA, half(bodyTintA + specLip * 0.65f)), 0.0h, 1.0h);

    // Smooth sub-pixel boundary blend against un-lensed background outside droplet
    half4 outerBase = layer.sample(position);
    half4 lensCol = half4(clamp(lensRGB, 0.0h, lensA), lensA);
    return mix(outerBase, lensCol, half(insideAlpha));
}
