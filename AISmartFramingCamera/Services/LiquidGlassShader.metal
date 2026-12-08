//
//  LiquidGlassShader.metal
//  AISmartFramingCamera
//
//  MSL 3.1 FP16 Unified Apple-Calibrated Liquid Glass Optical Engine for iOS 17–18 (v3 Band-Limited Zero-Aliasing Rebuild).
//  (Never executed on iOS 26+, which delegates 100% natively to Apple `.glassEffect` / `GlassEffectContainer`.)
//
//  v3 Anti-Aliasing & Optical Architecture:
//    - ZERO `fwidth()` 2x2 quad discontinuities -> analytical pixel-exact AA (`aa = 0.75 * invPixelScale`)
//    - Band-Limited Bell-Curve Specular Lip: strictly 0.0 at d = 0, rising smoothly to peak at edgePt ~ 0.75pt
//      and decaying rapidly inward -> eliminates Nyquist 1-pixel rim staircasing on BOTH 2x and 3x screens!
//    - Single continuous premultiplied compositing across shadow + glass body (NO hard `if (d > aa)` jump!)
//    - Interleaved Gradient Noise micro-dither (+/-0.45/255) eliminating 8-bit OLED banding on pure #000000 black
//    - Shared premultiplied-alpha direct-write `liquidGlassFragment` targeting double-buffered IOSurface (ZERO CAMetalLayer!)
//    - Two 120 FPS SwiftUI `[[stitchable]]` shaders (compiled automatically on iOS 17+):
//      1. `liquidGlassDarkChromeSurface` (.colorEffect) — sleek Apple Studio Smoked Crystal over #000000 (0 IOSurface, 0 CADisplayLink!)
//      2. `liquidGlassSlidingLens` (.layerEffect) — unified crystal magnifying sliding droplet for `ẢNH|PRO|VIDEO` & `.5|1x|2|3`
//

#include <metal_stdlib>
#ifndef NLG_STANDALONE_METAL_TEST
#include <SwiftUI/SwiftUI_Metal.h>
#endif
using namespace metal;

// MARK: - Shared Analytical SDF, Band-Limited Rim & OLED Micro-Dither Helpers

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

/// High-frequency Interleaved Gradient Noise in [-0.5, +0.5] / 255 to completely eliminate 8-bit OLED banding on #000000.
static inline float lgMicroDither(float2 pixelCoord) {
    float n = fract(52.9829189f * fract(dot(pixelCoord, float2(0.06711056f, 0.00583715f))));
    return (n - 0.5f) * (0.90f / 255.0f);
}

/// Band-limited bell-curve specular bevel lip:
/// Strictly 0.0 at d = 0 (zero Nyquist step jump!), peaks smoothly at edgePt ~ 0.72pt, decays cleanly inward.
struct LGBandRim {
    float lipMask;
    float shoulderMask;
    float primaryArc;
    float secondaryArc;
    float outerDarkTIR;
};

static inline LGBandRim lgEvalBandLimitedRim(float edgePt, float2 grad, float2 lightDirXY) {
    LGBandRim r;
    float dirDot = dot(grad, lightDirXY);
    r.primaryArc   = pow(clamp( dirDot, 0.0f, 1.0f), 1.80f);
    r.secondaryArc = pow(clamp(-dirDot, 0.0f, 1.0f), 2.30f);

    float outerRamp = smoothstep(0.18f, 1.15f, edgePt);
    float innerFall = exp(-pow(max(0.0f, edgePt - 0.85f) / 1.30f, 1.75f));
    r.lipMask      = outerRamp * innerFall;
    r.shoulderMask = outerRamp * exp(-pow(max(0.0f, edgePt - 0.75f) / 2.65f, 1.55f));
    // Gentle band-limited dark contact lip on shadow arc ONLY (no hard 1px black spike at d=0!)
    float tirRamp = smoothstep(0.12f, 0.65f, edgePt);
    r.outerDarkTIR = tirRamp * exp(-max(0.0f, edgePt - 0.45f) * 2.8f) * (1.0f - r.primaryArc * 0.85f) * 0.18f;
    return r;
}

/// Shared pure-math Apple Studio Smoked Crystal over #000000 OLED black (returns premultiplied RGBA).
static inline half4 lgEvalDarkChromeCrystal(
    float2 position,
    float2 viewSize,
    float cornerRadius,
    float pressAmount,
    float activeBoost,
    float2 lightDirXY,
    float pixelScale,
    float elevation
) {
    float scale = max(1.0f, pixelScale);
    float aa = clamp(1.00f / scale, 0.32f, 0.68f);

    float2 center = viewSize * 0.5f;
    // Slight 0.55pt inset so the full 2px outer AA ramp never clips against view frame bounds on 2x or 3x
    float2 halfExt = max(float2(2.0f), center - float2(0.55f));
    float r = clamp(cornerRadius, 0.0f, min(halfExt.x, halfExt.y));
    float4 xywh = float4(center, halfExt);
    float d = lgRoundedRectSDF(position, xywh, r);

    float insideAlpha = smoothstep(aa, -aa, d);
    if (insideAlpha <= 1e-4f) {
        return half4(0.0h);
    }

    // Analytic outward SDF gradient (4-tap central difference)
    constexpr float eps = 0.45f;
    float dR = lgRoundedRectSDF(position + float2(eps, 0.0f), xywh, r);
    float dL = lgRoundedRectSDF(position - float2(eps, 0.0f), xywh, r);
    float dD = lgRoundedRectSDF(position + float2(0.0f, eps), xywh, r);
    float dU = lgRoundedRectSDF(position - float2(0.0f, eps), xywh, r);
    float2 grad = float2(dR - dL, dD - dU);
    float gLen = length(grad);
    grad = (gLen > 1e-4f) ? (grad / gLen) : float2(0.0f);

    float2 Lxy = normalize(lightDirXY);
    float edgePt = max(0.0f, -d);
    LGBandRim rim = lgEvalBandLimitedRim(edgePt, grad, Lxy);

    // Smooth top-to-bottom ambient studio reflection dome (gives real thick crystal depth over #000000!)
    float2 normLocal = (position - center) / max(float2(6.0f), halfExt);
    float domeAlign = clamp(dot(-normLocal, Lxy) * 0.5f + 0.5f, 0.0f, 1.0f);
    float domeCurve = domeAlign * domeAlign;

    // Subtle cool-neutral smoked obsidian crystal base (20..36/255 — elevated & crisp without looking milky)
    float press = clamp(pressAmount, 0.0f, 1.0f);
    float boost = clamp(activeBoost, 0.0f, 1.0f);
    float elev  = clamp(elevation, 0.75f, 1.35f);
    float baseLum = (0.082f + 0.048f * domeCurve + 0.032f * press + 0.048f * boost) * elev;

    // Smooth band-limited directional specular catchlight (peaking ~72/255 top-left, ~44/255 bottom-right, ~22/255 satin perimeter)
    float rimSpec = (rim.lipMask * (rim.primaryArc * 0.24f + rim.secondaryArc * 0.12f + 0.055f) * (1.0f + 0.25f * press + 0.18f * boost)
                  + rim.shoulderMask * rim.primaryArc * 0.048f) * elev;

    float dither = lgMicroDither(position * scale);
    float3 rgb = float3(baseLum + rimSpec * 0.96f, baseLum + rimSpec * 0.98f, baseLum * 1.04f + rimSpec * 1.02f);
    rgb = clamp(rgb + float3(dither), 0.0f, 1.0f);

    // Premultiplied output for crisp CoreAnimation / SwiftUI compositing
    half a = half(clamp(insideAlpha * 0.94f, 0.0f, 1.0f));
    return half4(half3(rgb) * a, a);
}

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
    constant float4& offsetParams [[buffer(0)]],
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
    constant float4& offsetParams [[buffer(0)]],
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

// MARK: - Single-Pass Physical Liquid Glass Render Pipeline (Premultiplied Direct Output -> IOSurface!)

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
    float4 renderMetrics;       // (invPixelScale, shadowPadPt, darkChromeElevation, 0)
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

/// Premultiplied RGBA fragment shader directly targeting double-buffered IOSurface (blending disabled on pipeline!).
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
        1.0f / max(0.85f, 1.0f + press * 0.026f + stretch.x * 0.022f),
        1.0f / max(0.85f, 1.0f + press * 0.026f - stretch.x * 0.014f + stretch.y * 0.018f)
    );
    float2 pEval = (p - viewCenter) * scaleInv + viewCenter;

    float2 nearestCenter = viewCenter;
    float activeBoost = 0.0f;
    float d = lgEvalSceneSDF(pEval, u, nearestCenter, activeBoost);

    // Exact analytical pixel AA (ZERO `fwidth()` 2x2 quad staircasing!)
    float invScale = max(0.25f, u.renderMetrics.x);
    float pixelScale = 1.0f / invScale;
    float aa = clamp(1.00f * invScale, 0.32f, 0.68f);

    // Fast skip far outside shadow radius
    if (d > 8.5f) {
        return half4(0.0h);
    }

    // Soft floating ambient contact drop-shadow (evaluated continuously across boundary -> ZERO branch seam!)
    float2 dummyC;
    float dummyW;
    float dSh = lgEvalSceneSDF(pEval - float2(0.0f, 1.35f), u, dummyC, dummyW);
    float shAlpha = exp(-max(0.0f, dSh) * 0.52f) * (0.20f + 0.07f * press) * smoothstep(-aa, aa * 2.0f, d);
    half4 shadowPremul = half4(0.0h, 0.0h, 0.0h, half(shAlpha));

    float insideAlpha = smoothstep(aa, -aa, d);
    if (insideAlpha <= 1e-4f) {
        return shadowPremul;
    }

    // Analytic SDF outward 2D gradient (4-tap central difference)
    constexpr float eps = 0.45f;
    float dR = lgEvalSceneSDF(pEval + float2(eps, 0.0f), u, dummyC, dummyW);
    float dL = lgEvalSceneSDF(pEval - float2(eps, 0.0f), u, dummyC, dummyW);
    float dD = lgEvalSceneSDF(pEval + float2(0.0f, eps), u, dummyC, dummyW);
    float dU = lgEvalSceneSDF(pEval - float2(0.0f, eps), u, dummyC, dummyW);
    float2 grad = float2(dR - dL, dD - dU);
    float gLen = length(grad);
    grad = (gLen > 1e-4f) ? (grad / gLen) : float2(0.0f);

    // C^2 Apple Superellipse Meniscus Profile h(u) = (1 - (1 - u)^4)^(1/4)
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
        rippleShimmer += abs(rSlope) * 0.22f;
    }
    N = normalize(N);

    // Schlick Fresnel Reflectance
    float ior = u.opticalA.x;
    float r0Root = (1.0f - ior) / (1.0f + ior);
    float f0 = r0Root * r0Root;
    float omc = clamp(1.0f - N.z, 0.0f, 1.0f);
    float fresnel = f0 + (1.0f - f0) * (omc * omc * omc * omc * omc);

    // Band-Limited Directional Apple Specular Lip (ZERO jagged Nyquist cutoff!)
    float3 L = normalize(u.lightAndPress.xyz);
    float3 H = normalize(L + float3(0.0f, 0.0f, 1.0f));
    float ndoth = clamp(dot(N, H), 0.0f, 1.0f);
    LGBandRim rim = lgEvalBandLimitedRim(edgePt, grad, normalize(L.xy));

    float specLip      = rim.lipMask * (rim.primaryArc * 0.78f + rim.secondaryArc * 0.30f + 0.06f) * (1.0f + 0.22f * press);
    float specShoulder = rim.shoulderMask * rim.primaryArc * 0.16f;
    float specGlint    = pow(ndoth, 38.0f) * rimFactor * 0.22f;
    float specTotal    = clamp((specLip + specShoulder + specGlint + fresnel * 0.16f + rippleShimmer) * u.opticalB.z, 0.0f, 1.25f);

    float caustic = clamp(pow(rim.secondaryArc, 1.15f) * (rimFactor * rimFactor) * u.opticalB.w, 0.0f, 0.75f);

    bool hasLiveBackdrop = (u.windowFrameInBkg.z > 0.5f) && (u.extraFlags.z < 0.5f);
    int variant = int(u.extraFlags.y + 0.5f);
    float dither = lgMicroDither(p * pixelScale);

    half4 glassPremul;
    if (hasLiveBackdrop) {
        constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);

        float2 bkgPt = u.windowFrameInBkg.xy + p;
        float2 baseUV = bkgPt / bkgSize;

        float magnify = u.opticalB.y + press * 0.028f;
        float2 centerPull = ((pEval - nearestCenter) * (1.0f - 1.0f / max(1.0f, magnify))) / bkgSize;
        float2 lensUV = baseUV - centerPull * (1.0f - rimFactor * 0.45f);

        float dispWeight = smoothstep(0.10f, 0.84f, rimFactor);
        float disp = u.opticalA.y * dispWeight;
        float thick = u.opticalB.x * (1.0f + 0.20f * press);
        bool highQuality = (u.windowFrameInBkg.w > 0.5f);

        float2 dUV_G = lgSnellShiftUV(N, ior, thick, bkgSize);
        float2 uvG = clamp(lensUV + dUV_G, float2(0.002f), float2(0.998f));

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

        half luma = dot(refracted, half3(0.2126h, 0.7152h, 0.0722h));
        refracted = clamp(mix(half3(luma), refracted, 1.15h), 0.0h, 1.0h);

        float rawTint = clamp(u.tintRGBA.w, 0.0f, 0.85f);
        float calibratedTint = (variant == 0)
            ? clamp(rawTint * 0.44f + 0.05f, 0.12f, 0.36f)
            : clamp(rawTint * 0.30f + 0.02f, 0.04f, 0.20f);
        float brightProtect = smoothstep(0.58f, 0.92f, float(luma)) * ((variant == 0) ? 0.18f : 0.14f);
        half tintAlpha = half(clamp((calibratedTint + brightProtect) * (1.0f - 0.22f * activeBoost), 0.03f, 0.56f));

        half3 glassBody = mix(refracted, half3(u.tintRGBA.rgb), tintAlpha);
        float2 normLocal = (pEval - nearestCenter) / max(float2(8.0f), viewSize * 0.5f);
        float domeSheen = clamp(dot(-normLocal, normalize(L.xy)) * 0.5f + 0.5f, 0.0f, 1.0f);
        glassBody += half3(0.030h * half(domeSheen * domeSheen * (1.0f - rimFactor * 0.5f)));
        glassBody *= half(1.0f - rim.outerDarkTIR);

        half3 causticCol = mix(half3(1.0h), refracted * 1.40h, 0.55h) * half(caustic * 0.42f);
        half3 specCol = half3(0.98h, 0.99h, 1.00h) * half(specTotal * 0.54f);
        half3 finalRGB = clamp(glassBody + causticCol + specCol + half3(dither), 0.0h, 1.0h);

        // Premultiplied glass over opaque live backdrop (alpha = 1.0 inside glass)
        glassPremul = half4(finalRGB, 1.0h);
    } else {
        // Tier B Optical Mode (native UIVisualEffectView sheet overlay OR dark-chrome metaball)
        bool hasNativeBlurBehind = (u.extraFlags.w > 0.5f);
        float2 normLocal = (pEval - nearestCenter) / max(float2(8.0f), viewSize * 0.5f);
        float domeSheen = clamp(dot(-normLocal, normalize(L.xy)) * 0.5f + 0.5f, 0.0f, 1.0f);

        if (hasNativeBlurBehind) {
            float rimSpec = clamp(specLip * 0.64f + specShoulder * 0.30f + caustic * 0.18f + rippleShimmer * 0.42f, 0.0f, 0.85f);
            float gloss = domeSheen * domeSheen * 0.045f;
            float overlayA = clamp(rimSpec * 0.65f + gloss + rim.outerDarkTIR * 0.35f, 0.0f, 0.72f);
            half3 premulRGB = clamp((half3(0.98h, 0.99h, 1.00h) * half(rimSpec + gloss) + half3(dither)) * half(overlayA), 0.0h, half(overlayA));
            glassPremul = half4(premulRGB, half(overlayA));
        } else {
            // Calibrated Dark Studio Smoked Crystal over #000000 OLED black
            float elev = max(0.75f, u.renderMetrics.z);
            float baseLum = (0.082f + 0.048f * domeSheen * domeSheen + 0.032f * press + 0.048f * activeBoost) * elev;
            float rimSpec = (rim.lipMask * (rim.primaryArc * 0.24f + rim.secondaryArc * 0.12f + 0.055f)
                          + rim.shoulderMask * rim.primaryArc * 0.048f) * elev;
            float3 rgb = clamp(float3(baseLum + rimSpec * 0.96f, baseLum + rimSpec * 0.98f, baseLum * 1.04f + rimSpec * 1.02f) + float3(dither), 0.0f, 1.0f);
            half a = 0.94h;
            glassPremul = half4(half3(rgb) * a, a);
        }
    }

    // Single continuous premultiplied composite (shadow outside -> glass inside) -> ZERO edge aliasing!
    return mix(shadowPremul, glassPremul, half(insideAlpha));
}

// MARK: - 120 FPS SwiftUI [[stitchable]] Shaders (Zero CAMetalLayer, Zero IOSurface, Zero Background Purge!)

// MARK: - 120 FPS Unified Two-Body Optical Liquid Glass Panel + Sliding Droplet (Shared 1:1 by SwiftUI [[stitchable]] & macOS GPU CI!)

static inline float lgCapsuleSDF2D(float2 p, float2 center, float2 halfExt) {
    float2 he = max(float2(2.0f), halfExt);
    float r = min(he.x, he.y);
    float2 q = abs(p - center) - (he - float2(r));
    return length(max(q, float2(0.0f))) + min(max(q.x, q.y), 0.0f) - r;
}

/// Evaluates the ENTIRE outer `ẢNH | PRO | VIDEO` Liquid Glass Panel capsule (196x40pt centered in padded 224x68pt canvas)
/// with genuine convex curved glass bevel, band-limited dual-arc directional catchlights, dark optical TIR lip,
/// glass-on-glass caustic rim coupling near the sliding droplet, and adaptive dark-dock vs live-video translucency.
/// Strictly 100% achromatic neutral crystal (ZERO rainbow fringes, ZERO border clipping!).
struct LGOuterPanelSample {
    half4 premulColor;
    float2 textSamplePos;
};

static inline LGOuterPanelSample lgEvalTabGlassPanel(
    float2 position,
    float2 viewSize,
    float2 panelHalfSize,
    float2 lensCenter,
    float2 lensHalfSize,
    float activeLift,
    float2 lightDirXY,
    float pixelScale,
    float isVideoBackdrop
) {
    LGOuterPanelSample res;
    res.textSamplePos = clamp(position, float2(0.5f), viewSize - float2(0.5f));

    float lift = clamp(activeLift, 0.0f, 1.0f);
    float scale = max(1.0f, pixelScale);
    float aa = clamp(1.00f / scale, 0.32f, 0.68f);
    bool liveVid = (isVideoBackdrop > 0.5f);

    float2 panelCenter = viewSize * 0.5f;
    // Subtle organic liquid breath across the entire outer panel when finger presses/drags
    float2 effHalf = max(float2(8.0f), panelHalfSize * float2(1.0f + 0.014f * lift, 1.0f + 0.020f * lift));
    float dP = lgCapsuleSDF2D(position, panelCenter, effHalf);

    float insideP = smoothstep(aa, -aa, dP);

    // Continuous soft ambient shadow underneath the entire outer panel, tapered to exact 0 inside 14pt canvas padding
    float dShP = lgCapsuleSDF2D(position - float2(0.0f, 1.6f + 0.8f * lift), panelCenter, effHalf);
    float shTaper = smoothstep(9.5f, 2.0f, max(0.0f, dP));
    float shAlpha = (dP < 9.5f)
        ? exp(-max(0.0f, dShP) * 0.46f) * (liveVid ? 0.24f : 0.18f) * (1.0f - insideP) * shTaper
        : 0.0f;
    half4 shadowPremul = half4(0.0h, 0.0h, 0.0h, half(shAlpha));

    if (insideP <= 1e-4f) {
        res.premulColor = shadowPremul;
        return res;
    }

    // 4-tap analytical outward gradient on outer panel capsule
    constexpr float eps = 0.45f;
    float dR = lgCapsuleSDF2D(position + float2(eps, 0.0f), panelCenter, effHalf);
    float dL = lgCapsuleSDF2D(position - float2(eps, 0.0f), panelCenter, effHalf);
    float dD = lgCapsuleSDF2D(position + float2(0.0f, eps), panelCenter, effHalf);
    float dU = lgCapsuleSDF2D(position - float2(0.0f, eps), panelCenter, effHalf);
    float2 gradP = float2(dR - dL, dD - dU);
    float gLen = length(gradP);
    gradP = (gLen > 1e-4f) ? (gradP / gLen) : float2(0.0f);

    float edgePt = max(0.0f, -dP);
    float bevelP = 8.4f;
    float uP = clamp(edgePt / bevelP, 0.0f, 1.0f);
    float tP = 1.0f - uP;

    // Circular blown-glass meniscus normal (temoki/lq physics: h = sqrt(R^2 - (R-edge)^2))
    float nCosP = clamp(tP, 0.0f, 0.97f);
    float nSinP = sqrt(max(0.04f, 1.0f - nCosP * nCosP));
    float3 Np = normalize(float3(gradP * nCosP, nSinP));

    // Gentle optical edge meniscus bend inside the outer panel's curved glass rim
    float2 rimBend = gradP * pow(tP, 2.25f) * 0.72f;
    res.textSamplePos = clamp(position - rimBend, float2(0.5f), viewSize - float2(0.5f));

    // Continuous velvety Schlick Fresnel wall along the entire outer crystal perimeter
    float omcP = clamp(1.0f - Np.z, 0.0f, 1.0f);
    float rimRampSmooth = smoothstep(0.20f, 1.85f, edgePt); // 5px band-limited ramp at 3x -> zero aliasing!
    float fresnelP = pow(omcP, 2.35f) * rimRampSmooth;

    // Dual-Diagonal Crystalline Glare Catchlights (DnV1eX/LiquidGlassKit + temoki/lq):
    // Bright upper-left primary arc + luminous opposing bottom-right internal bounce arc
    float2 Lxy = normalize(lightDirXY);
    float dirDot = dot(gradP, Lxy);
    float relAngle = atan2(gradP.y, gradP.x) - atan2(Lxy.y, Lxy.x);
    float dualLobe = pow(0.5f + 0.5f * cos(relAngle * 2.0f), 1.85f);
    float sideBias = mix(0.68f, 1.00f, smoothstep(-0.30f, 0.30f, dirDot));
    float glareArc = dualLobe * sideBias;

    // Blinn-Phong dual studio specular glint + soft inward bevel bleed (temoki/lq)
    float3 L1 = normalize(float3(Lxy, 0.68f));
    float3 L2 = normalize(float3(-Lxy, 0.68f));
    float3 H1 = normalize(L1 + float3(0.0f, 0.0f, 1.0f));
    float3 H2 = normalize(L2 + float3(0.0f, 0.0f, 1.0f));
    float ndh1 = max(0.0f, dot(Np, H1));
    float ndh2 = max(0.0f, dot(Np, H2));
    float sharpGlint = (pow(ndh1, 28.0f) + 0.52f * pow(ndh2, 28.0f)) * rimRampSmooth * tP;
    float softBleed  = (pow(ndh1, 6.5f)  + 0.42f * pow(ndh2, 6.5f))  * rimRampSmooth * pow(tP, 1.15f);

    // Glass-on-glass caustic rim coupling: bright wave glides smoothly along the outer crystal walls above/below droplet!
    float proxX = exp(-pow((position.x - lensCenter.x) / max(18.0f, lensHalfSize.x * 1.15f), 2.0f));
    float causticCoupling = 1.0f + proxX * (0.18f + 0.38f * lift);

    // Smooth overhead studio dome reflection + subtle dark concave chamber depth for real crystal contrast on OLED
    float2 normP = (position - panelCenter) / max(float2(8.0f), effHalf);
    float domeAlign = clamp(dot(-normP, Lxy) * 0.5f + 0.5f, 0.0f, 1.0f);
    float domeCurve = domeAlign * domeAlign;
    float vertShelf = 1.0f - 0.24f * (1.0f - normP.y * normP.y);

    // Band-limited crystalline outer bevel lip (strictly 0 at dP=0, rises smoothly over ~5px at 3x to luminous ~150/255!)
    float lipEnvelope = rimRampSmooth * exp(-pow(max(0.0f, edgePt - 1.24f) / 1.85f, 1.75f));
    float specPanel = (lipEnvelope * (glareArc * 0.62f + 0.145f)
                     + fresnelP * 0.30f
                     + sharpGlint * 0.22f
                     + softBleed * 0.095f) * causticCoupling;

    // Subtle internal dark TIR thickness contour on shadow-facing outer wall
    float tirRamp = smoothstep(0.16f, 0.72f, edgePt);
    float darkTIR = tirRamp * exp(-max(0.0f, edgePt - 0.48f) * 2.5f) * (1.0f - clamp(dirDot, 0.0f, 1.0f) * 0.85f) * (liveVid ? 0.12f : 0.16f);
    float dither = lgMicroDither(position * scale);

    half4 panelGlassPremul;
    if (liveVid) {
        // Translucent luminous crystal over live 9:16 Video `.ultraThinMaterial` camera feed
        float bodyLum = (0.044f + 0.052f * domeCurve) * vertShelf;
        float bodyA = 0.34f;
        float frontLight = clamp(specPanel * 1.08f, 0.0f, 0.78f);
        float outA = clamp(bodyA + frontLight * (1.0f - bodyA) * 0.90f, 0.0f, 0.94f);
        float lum = clamp(bodyLum * bodyA * (1.0f - darkTIR) + frontLight * 0.82f + dither, 0.0f, outA);
        panelGlassPremul = half4(half(lum), half(lum), half(lum), half(outA));
    } else {
        // Sculpted Blown Obsidian Liquid Crystal over #000000 OLED Photo/Pro dock:
        // Deep dark glass chamber (~14..24/255) framed by bright dual-diagonal silver crystal walls (~150..175/255)!
        float baseLum = (0.050f + 0.042f * domeCurve + 0.016f * proxX * lift) * vertShelf;
        float lum = clamp((baseLum * (1.0f - darkTIR)) + specPanel + dither, 0.0f, 1.0f);
        half a = 0.95h;
        half premulL = half(lum) * a;
        panelGlassPremul = half4(premulL, premulL, premulL, a);
    }

    res.premulColor = mix(shadowPremul, panelGlassPremul, half(insideP));
    return res;
}

static inline half4 lgCompositeTextOverPanel(half4 textPremul, half4 panelPremul) {
    half aT = clamp(textPremul.a, 0.0h, 1.0h);
    half3 rgb = clamp(textPremul.rgb + panelPremul.rgb * (1.0h - aT), 0.0h, 1.0h);
    half a = clamp(aT + panelPremul.a * (1.0h - aT), 0.0h, 1.0h);
    return half4(min(rgb, half3(a)), a);
}

struct LGTabDropletGeo {
    float insideAlpha;
    float shadowAlpha;
    float2 samplePos;
    float rimSpec;
    float innerFresnel;
    float outerDarkEdge;
    float domeGlow;
    float dither;
};

static inline LGTabDropletGeo lgEvalTabDropletGeo(
    float2 position,
    float2 viewSize,
    float2 lensCenter,
    float2 lensHalfSize,
    float activeLift,
    float2 lightDirXY,
    float pixelScale
) {
    LGTabDropletGeo g;
    float lift = clamp(activeLift, 0.0f, 1.0f);
    float scale = max(1.0f, pixelScale);
    float aa = clamp(1.00f / scale, 0.32f, 0.68f);

    float d = lgCapsuleSDF2D(position, lensCenter, lensHalfSize);
    g.insideAlpha = smoothstep(aa, -aa, d);

    // Continuous soft floating contact shadow tapered cleanly to exact 0 inside the 14pt padded canvas (ZERO border clipping!)
    float dSh = lgCapsuleSDF2D(position - float2(0.0f, 1.3f + lift * 1.9f), lensCenter, lensHalfSize);
    float shTaper = smoothstep(10.0f, 2.5f, max(0.0f, d));
    g.shadowAlpha = (d < 10.0f)
        ? exp(-max(0.0f, dSh) * 0.42f) * (0.09f + 0.24f * lift) * (1.0f - g.insideAlpha) * shTaper
        : 0.0f;

    if (g.insideAlpha <= 1e-4f) {
        g.samplePos = position;
        g.rimSpec = 0.0f;
        g.innerFresnel = 0.0f;
        g.outerDarkEdge = 0.0f;
        g.domeGlow = 0.0f;
        g.dither = 0.0f;
        return g;
    }

    // Smooth analytic 4-tap outward SDF gradient
    constexpr float eps = 0.45f;
    float dR = lgCapsuleSDF2D(position + float2(eps, 0.0f), lensCenter, lensHalfSize);
    float dL = lgCapsuleSDF2D(position - float2(eps, 0.0f), lensCenter, lensHalfSize);
    float dD = lgCapsuleSDF2D(position + float2(0.0f, eps), lensCenter, lensHalfSize);
    float dU = lgCapsuleSDF2D(position - float2(0.0f, eps), lensCenter, lensHalfSize);
    float2 grad = float2(dR - dL, dD - dU);
    float gLen = length(grad);
    grad = (gLen > 1e-4f) ? (grad / gLen) : float2(0.0f);

    // Circular blown-glass water meniscus profile (temoki/lq): smooth rounded normal with ZERO edge singularity!
    float edgePt = max(0.0f, -d);
    float bevelW = mix(5.2f, 11.4f, lift);
    float u = clamp(edgePt / bevelW, 0.0f, 1.0f);
    float t = 1.0f - u;
    float nCos = clamp(t * mix(0.62f, 0.96f, lift), 0.0f, 0.96f);
    float nSin = sqrt(max(0.04f, 1.0f - nCos * nCos));
    float3 N = normalize(float3(grad * nCos, nSin));

    // True Snell's Law Edge Refraction (DnV1eX/LiquidGlassKit) + Convex Water Magnification (100% achromatic -> ZERO rainbow!)
    float sinI = pow(t, 1.85f) * 0.84f;
    float thetaI = asin(sinI);
    float thetaT = asin(sinI / 1.48f);
    float snellShift = max(0.0f, -tan(thetaT - thetaI));

    float magnify = mix(1.018f, 1.135f, lift);
    float2 rel = position - lensCenter;
    float2 magShift = rel * (1.0f - 1.0f / magnify) * (1.0f - t * 0.28f);
    float2 bendShift = grad * snellShift * mix(0.65f, 11.5f, lift);
    g.samplePos = clamp(position - magShift - bendShift, float2(0.5f), viewSize - float2(0.5f));

    // Dual-Diagonal Crystalline Glare & Blinn-Phong Studio Glint (DnV1eX/LiquidGlassKit + temoki/lq)
    float2 Lxy = normalize(lightDirXY);
    float dirDot = dot(grad, Lxy);
    float relAngle = atan2(grad.y, grad.x) - atan2(Lxy.y, Lxy.x);
    float dualLobe = pow(0.5f + 0.5f * cos(relAngle * 2.0f), 1.90f);
    float sideBias = mix(0.64f, 1.00f, smoothstep(-0.30f, 0.30f, dirDot));
    float glareArc = dualLobe * sideBias;

    float2 relNorm = rel / max(float2(6.0f), lensHalfSize);
    float domeAlign = clamp(dot(-relNorm, Lxy) * 0.5f + 0.5f, 0.0f, 1.0f);
    g.domeGlow = domeAlign * domeAlign * mix(0.036f, 0.052f, lift);

    // Band-limited smooth ramp (~5px at 3x) keeps overhanging bright crystal lip 100% silky with ZERO staircasing!
    float rimRamp = smoothstep(0.22f, 1.82f, edgePt);
    float omc = clamp(1.0f - N.z, 0.0f, 1.0f);
    g.innerFresnel = pow(omc, 2.20f) * mix(0.09f, 0.34f, lift) * rimRamp;

    float3 L1 = normalize(float3(Lxy, 0.65f));
    float3 L2 = normalize(float3(-Lxy, 0.65f));
    float3 H1 = normalize(L1 + float3(0.0f, 0.0f, 1.0f));
    float3 H2 = normalize(L2 + float3(0.0f, 0.0f, 1.0f));
    float sharpGlint = (pow(max(0.0f, dot(N, H1)), 32.0f) + 0.50f * pow(max(0.0f, dot(N, H2)), 32.0f)) * rimRamp * t;

    float lipEnv = rimRamp * exp(-pow(max(0.0f, edgePt - 1.15f) / 1.65f, 1.75f));
    g.rimSpec = lipEnv * (glareArc * mix(0.38f, 0.66f, lift) + mix(0.065f, 0.115f, lift))
              + sharpGlint * mix(0.10f, 0.24f, lift);

    // Subtle dark optical meniscus contour along non-lit edge for crisp glass thickness
    float tirRamp = smoothstep(0.18f, 0.72f, edgePt);
    g.outerDarkEdge = tirRamp * exp(-max(0.0f, edgePt - 0.45f) * 2.5f) * mix(0.06f, 0.24f, lift) * (1.0f - clamp(dirDot, 0.0f, 1.0f) * 0.72f);
    g.dither = lgMicroDither(position * scale);
    return g;
}

static inline half4 lgApplyDropletShadow(half4 outerBase, float shadowAlpha) {
    if (shadowAlpha <= 1e-4f) return outerBase;
    half sh = half(shadowAlpha);
    half3 rgb = outerBase.rgb * (1.0h - sh * 0.62h);
    half a = clamp(outerBase.a + sh * 0.50h * (1.0h - outerBase.a), 0.0h, 1.0h);
    return half4(min(rgb, half3(a)), a);
}

static inline half4 lgComposeTabDroplet(half4 outerBase, half4 refrSample, LGTabDropletGeo g, float activeLift) {
    float lift = clamp(activeLift, 0.0f, 1.0f);
    half4 shadowOuter = lgApplyDropletShadow(outerBase, g.shadowAlpha);

    // Crisp refracted outer Liquid Glass panel + text (100% achromatic neutral crystal — zero rainbow smear!)
    half refrA = clamp(refrSample.a, 0.0h, 1.0h);
    half3 refrRGB = min(half3(refrA), refrSample.rgb * half(mix(1.03f, 1.09f, lift)));

    // Dual-state glass body: clearly separated luminous crystal pill at rest -> melts crystal-clear water when held!
    half bodyLift = half(mix(0.195f, 0.014f, lift) + g.domeGlow);
    half volMinA  = half(mix(0.20f, 0.11f, lift));
    half baseA    = clamp(refrA + volMinA * (1.0h - refrA), 0.0h, 1.0h);

    // Screen-like neutral lift elevates dark glass track smoothly at rest without washing out crisp white text
    half3 baseRGB = clamp(refrRGB + max(half3(0.0h), half3(baseA) - refrRGB) * bodyLift, 0.0h, half3(baseA));
    baseRGB *= half(1.0f - g.outerDarkEdge);

    // Front-surface neutral silver-white Fresnel wall + dual-diagonal glare catchlight ON TOP of glass
    half frontLight = half(clamp(g.rimSpec + g.innerFresnel, 0.0f, 0.94f));
    half compA = clamp(baseA + frontLight * (1.0h - baseA) * 0.88h, 0.0h, 1.0h);
    half3 compRGB = clamp(baseRGB + half3(frontLight * 0.78h) + half3(g.dither), 0.0h, half3(compA));

    return mix(shadowOuter, half4(compRGB, compA), half(g.insideAlpha));
}

// MARK: - 120 FPS SwiftUI [[stitchable]] Shaders (Zero CAMetalLayer, Zero IOSurface, Zero Background Purge!)

#ifndef NLG_STANDALONE_METAL_TEST

/// 120 FPS Native CoreAnimation Dark-Chrome Liquid Glass Surface (.colorEffect).
[[ stitchable ]] half4 liquidGlassDarkChromeSurface(
    float2 position,
    half4 currentColor,
    float2 viewSize,
    float cornerRadius,
    float pressAmount,
    float activeBoost,
    float2 lightDirXY,
    float pixelScale,
    float elevation
) {
    (void)currentColor;
    return lgEvalDarkChromeCrystal(position, viewSize, cornerRadius, pressAmount, activeBoost, lightDirXY, pixelScale, elevation);
}

/// 120 FPS Unified Two-Body Liquid Glass Panel + Sliding Droplet for `ẢNH | PRO | VIDEO` (.layerEffect).
/// Renders BOTH the entire sculpted outer Liquid Glass panel AND the magnifying inner sliding droplet in one GPU pass,
/// refracting BOTH the crisp typography AND the outer glass panel's luminous rim with ZERO clipping & ZERO color fringes!
[[ stitchable ]] half4 liquidGlassTabDroplet(
    float2 position,
    SwiftUI::Layer layer,
    float2 viewSize,
    float2 panelHalfSize,
    float2 lensCenter,
    float2 lensHalfSize,
    float activeLift,
    float2 lightDirXY,
    float pixelScale,
    float isVideoBackdrop
) {
    LGTabDropletGeo g = lgEvalTabDropletGeo(position, viewSize, lensCenter, lensHalfSize, activeLift, lightDirXY, pixelScale);
    LGOuterPanelSample outerPanel = lgEvalTabGlassPanel(
        position, viewSize, panelHalfSize, lensCenter, lensHalfSize, activeLift, lightDirXY, pixelScale, isVideoBackdrop
    );
    half4 outerText = layer.sample(outerPanel.textSamplePos);
    half4 outerComposed = lgCompositeTextOverPanel(outerText, outerPanel.premulColor);
    if (g.insideAlpha <= 1e-4f) {
        return lgApplyDropletShadow(outerComposed, g.shadowAlpha);
    }

    // Inside the water droplet: refract BOTH the outer Liquid Glass panel's luminous bevel rim AND the crisp text!
    LGOuterPanelSample refrPanel = lgEvalTabGlassPanel(
        g.samplePos, viewSize, panelHalfSize, lensCenter, lensHalfSize, activeLift, lightDirXY, pixelScale, isVideoBackdrop
    );
    half4 refrText = layer.sample(g.samplePos);
    half4 refrComposed = lgCompositeTextOverPanel(refrText, refrPanel.premulColor);
    return lgComposeTabDroplet(outerComposed, refrComposed, g, activeLift);
}

/// Legacy compatibility entry point delegating to the unified two-body Liquid Glass panel + droplet shader.
[[ stitchable ]] half4 liquidGlassSlidingLens(
    float2 position,
    SwiftUI::Layer layer,
    float2 viewSize,
    float2 lensCenter,
    float2 lensHalfSize,
    float activeLift,
    float2 lightDirXY,
    float pixelScale,
    float lensStyleMode
) {
    (void)lensStyleMode;
    float2 defaultPanelHalf = max(float2(16.0f), viewSize * 0.5f - float2(14.0f));
    LGTabDropletGeo g = lgEvalTabDropletGeo(position, viewSize, lensCenter, lensHalfSize, activeLift, lightDirXY, pixelScale);
    LGOuterPanelSample outerPanel = lgEvalTabGlassPanel(
        position, viewSize, defaultPanelHalf, lensCenter, lensHalfSize, activeLift, lightDirXY, pixelScale, 0.0f
    );
    half4 outerText = layer.sample(outerPanel.textSamplePos);
    half4 outerComposed = lgCompositeTextOverPanel(outerText, outerPanel.premulColor);
    if (g.insideAlpha <= 1e-4f) {
        return lgApplyDropletShadow(outerComposed, g.shadowAlpha);
    }
    LGOuterPanelSample refrPanel = lgEvalTabGlassPanel(
        g.samplePos, viewSize, defaultPanelHalf, lensCenter, lensHalfSize, activeLift, lightDirXY, pixelScale, 0.0f
    );
    half4 refrText = layer.sample(g.samplePos);
    half4 refrComposed = lgCompositeTextOverPanel(refrText, refrPanel.premulColor);
    return lgComposeTabDroplet(outerComposed, refrComposed, g, activeLift);
}

#else
// Standalone macOS Metal CI Test Kernels exposing the EXACT production MSL math for automated rim & zero-color-fringe audits!
kernel void liquidGlassTestDarkChromeKernel(
    texture2d<half, access::write> outTex [[texture(0)]],
    constant float4& paramsA [[buffer(0)]], // (viewW, viewH, cornerRadius, pixelScale)
    constant float4& paramsB [[buffer(1)]], // (pressAmount, activeBoost, lightX, lightY)
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outTex.get_width();
    uint h = outTex.get_height();
    if (gid.x >= w || gid.y >= h) return;
    float scale = max(1.0f, paramsA.w);
    float2 posPt = (float2(gid) + 0.5f) / scale;
    half4 col = lgEvalDarkChromeCrystal(posPt, paramsA.xy, paramsA.z, paramsB.x, paramsB.y, paramsB.zw, scale, 1.02f);
    outTex.write(col, gid);
}

kernel void liquidGlassTestTabDropletKernel(
    texture2d<half, access::sample> inTex  [[texture(0)]],
    texture2d<half, access::write>  outTex [[texture(1)]],
    constant float4& paramsA [[buffer(0)]], // (viewW, viewH, lensCenterX, lensCenterY)
    constant float4& paramsB [[buffer(1)]], // (lensHalfW, lensHalfH, activeLift, pixelScale)
    constant float4& paramsC [[buffer(2)]], // (lightX, lightY, panelHalfW, panelHalfH)
    constant float4& paramsD [[buffer(3)]], // (isVideoBackdrop, 0, 0, 0)
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = outTex.get_width();
    uint h = outTex.get_height();
    if (gid.x >= w || gid.y >= h) return;
    constexpr sampler linSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float scale = max(1.0f, paramsB.w);
    float2 viewSize = max(float2(1.0f), paramsA.xy);
    float2 panelHalf = (paramsC.z > 4.0f && paramsC.w > 4.0f) ? paramsC.zw : float2(98.0f, 20.0f);
    float isVid = paramsD.x;
    float2 posPt = (float2(gid) + 0.5f) / scale;

    LGTabDropletGeo g = lgEvalTabDropletGeo(posPt, viewSize, paramsA.zw, paramsB.xy, paramsB.z, paramsC.xy, scale);
    LGOuterPanelSample outerPanel = lgEvalTabGlassPanel(
        posPt, viewSize, panelHalf, paramsA.zw, paramsB.xy, paramsB.z, paramsC.xy, scale, isVid
    );
    half4 outerText = inTex.sample(linSampler, outerPanel.textSamplePos / viewSize);
    half4 outerComposed = lgCompositeTextOverPanel(outerText, outerPanel.premulColor);
    if (g.insideAlpha <= 1e-4f) {
        outTex.write(lgApplyDropletShadow(outerComposed, g.shadowAlpha), gid);
        return;
    }
    LGOuterPanelSample refrPanel = lgEvalTabGlassPanel(
        g.samplePos, viewSize, panelHalf, paramsA.zw, paramsB.xy, paramsB.z, paramsC.xy, scale, isVid
    );
    half4 refrText = inTex.sample(linSampler, g.samplePos / viewSize);
    half4 refrComposed = lgCompositeTextOverPanel(refrText, refrPanel.premulColor);
    outTex.write(lgComposeTabDroplet(outerComposed, refrComposed, g, paramsB.z), gid);
}
#endif
