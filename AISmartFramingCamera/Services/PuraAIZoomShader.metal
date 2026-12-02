//
//  PuraAIZoomShader.metal
//  AISmartFramingCamera
//
//  60/120fps Huawei Pura 80 Ultra AI Zoom GPU Fragment Shader (MSL 3.1 / iOS 17+ SwiftUI colorEffect)
//  Measured directly from 60fps 1440x2560 reference footage:
//  - Dual-Octave Coupled Lattice: 1x fine Gaussian-pearl halftone wave revealing a persistent
//    2x coarse architectural pearl-white anchor sub-grid behind the passing wavefront.
//  - Organic FBM noise-warped radial wave with caustic intensity dappling & unhurried kinematics.
//  - Radial Chromatic Dispersion across the wave band:
//    Leading outer edge (cool champagne pearl) -> Crest (sunlit rose-gold) -> Trailing inner edge (sunset coral).
//  - Continuous unbroken razor-clean liquid champagne-gold / sunset coral / silver-pearl SDF perimeter rim
//    (zero 4-bar disconnects, zero neon rainbow).
//

#include <metal_stdlib>
using namespace metal;

static inline float puraHash21(float2 p) {
    float n = sin(dot(p, float2(127.1f, 311.7f))) * 43758.5453123f;
    return n - floor(n);
}

static inline float puraValueNoise2D(float2 p) {
    float2 i = floor(p);
    float2 f = p - i;
    float2 u = f * f * (3.0f - 2.0f * f);

    float a = puraHash21(i);
    float b = puraHash21(i + float2(1.0f, 0.0f));
    float c = puraHash21(i + float2(0.0f, 1.0f));
    float d = puraHash21(i + float2(1.0f, 1.0f));

    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

static inline float puraFbm2(float2 p) {
    return 0.65f * puraValueNoise2D(p)
         + 0.35f * puraValueNoise2D(p * 2.03f + float2(11.7f, -7.3f));
}

static inline float puraRoundedRectSDF(float2 p, float2 halfExtents, float radius) {
    float2 q = abs(p) - (halfExtents - float2(radius));
    float outside = length(max(q, float2(0.0f)));
    float inside = min(max(q.x, q.y), 0.0f);
    return outside + inside - radius;
}

static inline float3 puraSampleRimRGB(float uRaw) {
    float u = uRaw - floor(uRaw);

    constexpr float3 c0 = float3(1.000f, 0.835f, 0.360f); // 0.00 Top: Sunlit Champagne Gold
    constexpr float3 c1 = float3(1.000f, 0.655f, 0.220f); // 0.16 Upper-Right: Rich Amber Gold
    constexpr float3 c2 = float3(0.980f, 0.495f, 0.380f); // 0.30 Right: Sunset Coral Peach
    constexpr float3 c3 = float3(0.935f, 0.585f, 0.760f); // 0.45 Bottom-Right: Soft Rose Blush
    constexpr float3 c4 = float3(0.760f, 0.825f, 0.995f); // 0.62 Bottom: Cool Periwinkle Silver
    constexpr float3 c5 = float3(0.925f, 0.945f, 1.000f); // 0.80 Left: Whisper Pearl White
    constexpr float3 c6 = float3(1.000f, 0.785f, 0.460f); // 0.92 Upper-Left: Warm Honey Gold

    if (u < 0.16f) {
        return mix(c0, c1, smoothstep(0.00f, 0.16f, u));
    } else if (u < 0.30f) {
        return mix(c1, c2, smoothstep(0.16f, 0.30f, u));
    } else if (u < 0.45f) {
        return mix(c2, c3, smoothstep(0.30f, 0.45f, u));
    } else if (u < 0.62f) {
        return mix(c3, c4, smoothstep(0.45f, 0.62f, u));
    } else if (u < 0.80f) {
        return mix(c4, c5, smoothstep(0.62f, 0.80f, u));
    } else if (u < 0.92f) {
        return mix(c5, c6, smoothstep(0.80f, 0.92f, u));
    } else {
        return mix(c6, c0, smoothstep(0.92f, 1.00f, u));
    }
}

[[ stitchable ]] half4 puraAIZoomOverlay(
    float2 position,
    half4 currentColor,
    float4 boxRect,       // (centerX, centerY, halfW, halfH) in SwiftUI points
    float4 timingParams,  // (totalAge, logProg, arrivalFade, cornerRadius)
    float4 styleParams    // (dotPitchPt, borderHalfW, borderHaloSigma, reserved)
) {
    (void)currentColor;

    float2 center = boxRect.xy;
    float2 halfExt = max(float2(8.0f), boxRect.zw);
    float totalAge = max(0.0f, timingParams.x);
    float logProg = clamp(timingParams.y, 0.0f, 1.0f);
    float arrivalFade = clamp(timingParams.z, 0.0f, 1.0f);
    float cornerR = clamp(timingParams.w, 2.0f, min(halfExt.x, halfExt.y) * 0.45f);

    float appear = smoothstep(0.0f, 0.14f, totalAge);
    float masterAlpha = appear * arrivalFade;
    if (masterAlpha <= 0.004f) {
        return half4(0.0h);
    }

    float2 p = position - center;
    float haloMargin = max(10.0f, styleParams.z * 3.8f);
    if (abs(p.x) > halfExt.x + haloMargin || abs(p.y) > halfExt.y + haloMargin) {
        return half4(0.0h);
    }

    float sdf = puraRoundedRectSDF(p, halfExt, cornerR);
    float halfDiag = max(16.0f, length(halfExt));

    // Premultiplied interior accumulator (dots + soft liquid wash)
    float3 outRGB = float3(0.0f);
    float outA = 0.0f;

    // =========================================================================
    // LAYER 1: DUAL-OCTAVE ORGANIC HALFTONE DOT WAVE + 2x ANCHOR TRAIL
    // =========================================================================
    if (sdf < 1.0f && totalAge > 0.005f && totalAge < 0.90f && logProg < 0.58f) {
        float insideMask = 1.0f - smoothstep(-1.1f, 0.7f, sdf);
        float pitchPt = max(3.2f, styleParams.x);

        constexpr float waveDur = 0.66f;
        float wtC = clamp(totalAge / waveDur, 0.0f, 1.38f);
        float easeP = wtC - 0.04f * sin(min(1.0f, wtC) * 6.2831853f);
        float rWave = halfDiag * (0.02f + 1.06f * easeP);
        float bandSigma = max(6.0f, halfDiag * (0.105f + 0.045f * min(1.0f, wtC)));
        float crestLift = 0.90f + 0.20f * smoothstep(0.35f, 0.85f, wtC);

        float nScale = 2.4f / max(36.0f, halfDiag);
        float nWarp = puraFbm2(p * nScale + float2(3.1f, -1.7f + totalAge * 0.40f)) - 0.5f;
        float nCaustic = puraFbm2(p * (nScale * 1.5f) + float2(-5.2f + totalAge * 0.30f, 2.4f));

        float dist = length(p);
        float warpedDist = dist + nWarp * (halfDiag * 0.19f);
        float signedD = (warpedDist - rWave) / bandSigma;

        float sigmaSide = (signedD >= 0.0f) ? 0.76f : 1.08f;
        float normSD = signedD / sigmaSide;
        float waveBand = exp(-0.5f * normSD * normSD);

        float causticMod = (0.76f + 0.36f * nCaustic) * crestLift;
        float waveEnv = smoothstep(0.0f, 0.12f, totalAge) * (1.0f - smoothstep(0.22f, 0.54f, logProg));
        float waveField = clamp(waveBand * causticMod * waveEnv, 0.0f, 1.25f);

        // Soft continuous volumetric light wash underneath the crest
        float washAlpha = clamp(waveBand * waveBand * causticMod * waveEnv * 0.14f, 0.0f, 0.20f) * insideMask;

        // Fixed symmetric Cartesian lattice centered on the crop box
        float2 g = p / pitchPt;
        float2 cellIdx = round(g);
        float2 localPos = g - cellIdx;

        int ci = int(abs(cellIdx.x) + 0.5f);
        int ri = int(abs(cellIdx.y) + 0.5f);
        bool isAnchor = ((ci & 1) == 0) && ((ri & 1) == 0);

        float dotSeed = puraHash21(cellIdx);
        float dotTwinkle = 0.84f + 0.16f * sin(totalAge * 9.5f - dist * 0.045f + dotSeed * 6.2831853f);

        float fineAct = clamp((waveField - (0.05f + 0.11f * dotSeed)) / 0.85f, 0.0f, 1.0f);
        fineAct = pow(max(0.0f, fineAct), 0.94f) * dotTwinkle;

        // Revealed 2x sparse anchor matrix behind passing wave, dissolving softly center-outward
        float passedMask = 1.0f - smoothstep(-0.65f, 0.25f, signedD);
        float anchorGlobalFade = (1.0f - smoothstep(0.58f, 0.82f, totalAge))
                               * (1.0f - smoothstep(0.18f, 0.46f, logProg));
        float rNorm = clamp(dist / halfDiag, 0.0f, 1.2f);
        float tailStart = 0.54f + 0.15f * rNorm;
        float tailEnd = 0.78f + 0.08f * rNorm;
        float radialTailFade = smoothstep(tailStart, max(tailStart + 0.02f, tailEnd), totalAge);
        float anchorEnv = clamp(1.0f - radialTailFade, 0.0f, 1.0f) * anchorGlobalFade;
        float anchorAct = isAnchor ? (passedMask * anchorEnv * (0.50f + 0.12f * dotSeed)) : 0.0f;

        // Soft optical Gaussian pearl dot profile (subtle L2.25 squircle micro-LED metric)
        float ax = max(0.0f, abs(localPos.x));
        float ay = max(0.0f, abs(localPos.y));
        float cellD = pow(max(1e-6f, pow(ax, 2.25f) + pow(ay, 2.25f)), 1.0f / 2.25f);

        float fineSigma = 0.105f + 0.132f * clamp(fineAct, 0.0f, 1.0f);
        float dFine = cellD / fineSigma;
        float fineGlow = exp(-0.5f * dFine * dFine);
        float dPin = cellD / (fineSigma * 0.48f);
        float finePin = exp(-0.5f * dPin * dPin) * 0.48f;
        float fineShape = clamp(fineGlow * 0.76f + finePin, 0.0f, 1.0f);

        float dAnc = cellD / 0.135f;
        float anchorShape = exp(-0.5f * dAnc * dAnc) * 0.88f;

        float fineAlphaRaw = fineShape * fineAct * 0.82f;
        float anchorAlphaRaw = anchorShape * anchorAct * 0.82f;
        float dotClip = 1.0f - smoothstep(-2.4f, -0.3f, sdf);
        float dotAlpha = clamp(max(fineAlphaRaw, anchorAlphaRaw), 0.0f, 0.88f) * dotClip * masterAlpha;
        washAlpha *= masterAlpha;

        // Radial chromatic dispersion across wave band
        float tLead = smoothstep(-0.10f, 0.75f, signedD);
        float tTrail = 1.0f - smoothstep(-1.10f, 0.15f, signedD);

        float3 dotCol = float3(1.00f, 0.88f, 0.72f); // Wave crest: sunlit rose-champagne
        dotCol = mix(dotCol, float3(0.99f, 0.98f, 0.96f), tLead);  // Outer leading: cool pearl champagne
        dotCol = mix(dotCol, float3(1.00f, 0.56f, 0.50f), tTrail); // Inner trailing: sunset coral-peach

        // Pure neutral pearl white for the revealed 2x coarse anchor dots
        float anchorDom = clamp((anchorAlphaRaw - fineAlphaRaw) / max(1e-4f, anchorAlphaRaw + 1e-4f), 0.0f, 1.0f);
        dotCol = mix(dotCol, float3(0.97f, 0.98f, 1.00f), anchorDom);

        // Crisp luminous pearl pinpoint lift at each active crest dot core
        float pinLift = finePin * clamp(fineAct, 0.0f, 1.0f) * 0.52f;
        dotCol = mix(dotCol, float3(1.0f), pinLift);

        float3 washPremult = (dotCol * float3(1.0f, 0.88f, 0.84f)) * washAlpha;
        float3 dotPremult = dotCol * dotAlpha;

        outRGB = dotPremult + washPremult * (1.0f - dotAlpha);
        outA = dotAlpha + washAlpha * (1.0f - dotAlpha);
    }

    // =========================================================================
    // LAYER 2: CONTINUOUS LIQUID CHAMPAGNE-GOLD / CORAL / PEARL PERIMETER RIM
    // =========================================================================
    float absSdf = abs(sdf);
    float borderHalfW = max(0.55f, styleParams.y) + 0.28f * logProg;
    float borderHaloW = max(1.50f, styleParams.z) + 0.85f * logProg;

    float3 finalRGB = outRGB;
    float finalA = outA;

    if (absSdf < borderHaloW * 3.5f) {
        float theta = atan2(p.y, p.x);
        float orbit = totalAge * (6.2831853f * 0.14f);
        float uAngle = (theta + 1.5707963f - orbit) / 6.2831853f;
        float3 rimRGB = puraSampleRimRGB(uAngle);

        // Unbroken continuous luminous flow (0.44 whisper on cool pearl side -> 1.00 warm gold arc)
        float warmArc = 0.5f + 0.5f * cos(theta + 1.5707963f - orbit);
        float glowFlow = 0.44f + 0.56f * pow(max(0.0f, warmArc), 1.15f);

        float waveKiss = smoothstep(0.30f, 0.50f, totalAge)
                       * (1.0f - smoothstep(0.60f, 0.88f, totalAge))
                       * (1.0f - logProg);
        float rimPresence = 0.74f + 0.26f * smoothstep(0.18f, 0.46f, totalAge) + 0.18f * waveKiss;

        float coreLo = max(0.08f, borderHalfW - 0.36f);
        float coreHi = borderHalfW + 0.48f;
        float borderCore = 1.0f - smoothstep(coreLo, coreHi, absSdf);
        float hRatio = absSdf / borderHaloW;
        float borderHalo = exp(-0.5f * hRatio * hRatio) * (0.30f + 0.14f * waveKiss);

        float spec = borderCore * pow(max(0.0f, warmArc), 1.8f) * 0.28f;
        float3 bCol = mix(rimRGB, float3(1.0f), spec);
        float borderA = clamp((borderCore * 0.92f + borderHalo) * glowFlow * rimPresence * masterAlpha, 0.0f, 0.96f);

        finalRGB = clamp(bCol * borderA + outRGB * (1.0f - borderA), 0.0f, 1.0f);
        finalA = clamp(borderA + outA * (1.0f - borderA), 0.0f, 1.0f);
    }

    return half4(half3(finalRGB), half(finalA));
}
