//
//  PuraAIZoomShader.metal
//  AISmartFramingCamera
//
//  60/120fps Huawei Pura 80 Ultra AI Zoom GPU Fragment Shader (MSL 3.1 / iOS 17+ SwiftUI colorEffect)
//  Forensically calibrated frame-by-frame from 60fps 1440x2560 reference footage (202611290900):
//  - Phase 1a (0.03s -> 0.40s): Asymmetric multi-lobe organic plasma dot-matrix surge with micro-LED
//    bead swelling, hollow clear center eye, and radiant pearl-gold / sunset-coral / rose dispersion.
//  - Phase 1b (0.34s -> 0.62s): Border golden impact bloom as the dense 1x wavefront slams the crop
//    edges, snap-revealing a crisp gleaming 2x architectural constellation that dissolves center-outward.
//  - Phase 2 (expanding): World-locked 1:1 optical expansion with top-beam velocity luminance ramp
//    and sleek feathered vertical walls.
//  - Phase 3 (arrivalRim): C1-continuous zero-blink top-down liquid-gold (right) & hot-coral (left)
//    ignition cascade (0.00s -> 0.24s) transitioning into a living orbiting dual-comet OLED glass rim
//    with soft inward perimeter bloom.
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
    return 0.62f * puraValueNoise2D(p)
         + 0.38f * puraValueNoise2D(p * 2.07f + float2(11.7f, -7.3f));
}

static inline float puraRoundedRectSDF(float2 p, float2 halfExtents, float radius) {
    float2 q = abs(p) - (halfExtents - float2(radius));
    float outside = length(max(q, float2(0.0f)));
    float inside = min(max(q.x, q.y), 0.0f);
    return outside + inside - radius;
}

static inline float3 puraSampleRimRGB(float uRaw) {
    float u = uRaw - floor(uRaw);

    constexpr float3 c0 = float3(1.000f, 0.905f, 0.340f); // 0.00 Top: Electric Sunlit Gold
    constexpr float3 c1 = float3(1.000f, 0.640f, 0.180f); // 0.18 Upper-Right: Rich Liquid Amber
    constexpr float3 c2 = float3(1.000f, 0.360f, 0.360f); // 0.34 Right: Hot Sunset Coral-Red
    constexpr float3 c3 = float3(0.960f, 0.420f, 0.680f); // 0.49 Bottom-Right: Vivid Rose-Magenta
    constexpr float3 c4 = float3(0.840f, 0.900f, 1.000f); // 0.64 Bottom: Cool Ice Pearl
    constexpr float3 c5 = float3(0.985f, 0.985f, 1.000f); // 0.79 Left: Pure Pearl White
    constexpr float3 c6 = float3(1.000f, 0.820f, 0.380f); // 0.91 Upper-Left: Warm Honey Gold

    if (u < 0.18f) {
        return mix(c0, c1, smoothstep(0.00f, 0.18f, u));
    } else if (u < 0.34f) {
        return mix(c1, c2, smoothstep(0.18f, 0.34f, u));
    } else if (u < 0.49f) {
        return mix(c2, c3, smoothstep(0.34f, 0.49f, u));
    } else if (u < 0.64f) {
        return mix(c3, c4, smoothstep(0.49f, 0.64f, u));
    } else if (u < 0.79f) {
        return mix(c4, c5, smoothstep(0.64f, 0.79f, u));
    } else if (u < 0.91f) {
        return mix(c5, c6, smoothstep(0.79f, 0.91f, u));
    } else {
        return mix(c6, c0, smoothstep(0.91f, 1.00f, u));
    }
}

[[ stitchable ]] half4 puraAIZoomOverlay(
    float2 position,
    half4 currentColor,
    float4 boxRect,       // (centerX, centerY, halfW, halfH) in SwiftUI points
    float4 timingParams,  // (totalAge, logProg, arrivalFade, cornerRadius)
    float4 styleParams    // (dotPitchPt, borderHalfW, borderHaloSigma, arrivalAge [-1 when not arrived])
) {
    (void)currentColor;

    float2 center = boxRect.xy;
    float2 halfExt = max(float2(8.0f), boxRect.zw);
    float totalAge = max(0.0f, timingParams.x);
    float logProg = clamp(timingParams.y, 0.0f, 1.0f);
    float arrivalFade = clamp(timingParams.z, 0.0f, 1.0f);
    float cornerR = clamp(timingParams.w, 2.0f, min(halfExt.x, halfExt.y) * 0.45f);
    float arrivalAge = styleParams.w;

    float appear = smoothstep(0.0f, 0.08f, totalAge);
    float masterAlpha = appear * arrivalFade;
    if (masterAlpha <= 0.004f) {
        return half4(0.0h);
    }

    float2 p = position - center;
    float haloMargin = max(24.0f, styleParams.z * 7.0f);
    if (abs(p.x) > halfExt.x + haloMargin || abs(p.y) > halfExt.y + haloMargin) {
        return half4(0.0h);
    }

    float sdf = puraRoundedRectSDF(p, halfExt, cornerR);
    bool layer1Active = (totalAge > 0.01f && totalAge < 0.78f && logProg < 0.42f);

    // 120fps fast-path: skip deep interior pixels completely once dot wave finishes (zero seam vs inwardGlowW * 3.6)
    float maxInwardCull = (5.5f + 9.5f * logProg) * 3.8f + 2.0f;
    if (!layer1Active && (sdf > haloMargin || sdf < -maxInwardCull)) {
        return half4(0.0h);
    }

    float halfDiag = max(16.0f, length(halfExt));

    float3 outRGB = float3(0.0f);
    float outA = 0.0f;
    float borderWaveSurge = 0.0f;

    // =========================================================================
    // LAYER 1: ASYMMETRIC ORGANIC PLASMA DOT WAVE -> BORDER SLAM -> 2X CONSTELLATION SNAP
    // Timed completely inside the 0.62s preview hold before optical zoom launches
    // =========================================================================
    if (layer1Active && sdf < 12.0f) {
        float insideMask = 1.0f - smoothstep(-1.0f, 0.8f, sdf);
        float pitchPt = max(3.4f, styleParams.x);

        // Slight organic offset ignition center matching real Pura footage
        float2 op = p - float2(halfExt.x * 0.05f, halfExt.y * 0.07f);
        float dist = length(op);
        float ang = atan2(op.y, op.x);

        // Kinetic wave progression: erupts at 0.03s -> slams all 4 borders around 0.36s-0.41s
        float waveT = max(0.0f, (totalAge - 0.03f) / 0.36f);
        float easeW = waveT * (0.86f + 0.14f * min(1.0f, waveT));
        float rWave = halfDiag * (0.04f + 1.12f * easeW);
        float bandSigma = max(8.0f, halfDiag * (0.140f + 0.045f * min(1.0f, waveT)));

        // Multi-lobe organic FBM + directional crescent harmonics (avoids sterile geometric circle)
        float nScale = 2.6f / max(36.0f, halfDiag);
        float nWarp = puraFbm2(p * nScale + float2(3.1f, -1.7f + totalAge * 0.85f)) - 0.5f;
        float lobe = 0.14f * cos(2.0f * ang - 1.05f + totalAge * 0.70f)
                   + 0.09f * sin(3.0f * ang + 0.55f);
        float warpedDist = dist + (nWarp * 0.30f + lobe) * halfDiag;

        float signedD = (warpedDist - rWave) / bandSigma;
        float sigmaSide = (signedD >= 0.0f) ? 0.80f : 0.90f;
        float normSD = signedD / sigmaSide;
        float waveBand = exp(-0.5f * normSD * normSD);

        float nCaustic = puraFbm2(p * (nScale * 1.45f) + float2(-4.2f + totalAge * 0.55f, 2.7f));
        float crescentMod = 0.70f + 0.50f * (0.5f + 0.5f * cos(ang - 0.65f - totalAge * 1.80f));
        float causticMod = (0.74f + 0.40f * nCaustic) * crescentMod;

        float crestSurge = 0.94f + 0.34f * smoothstep(0.18f, 0.35f, totalAge);
        float waveEnv = smoothstep(0.02f, 0.08f, totalAge)
                      * (1.0f - smoothstep(0.39f, 0.50f, totalAge))
                      * (1.0f - smoothstep(0.08f, 0.35f, logProg));
        float waveField = clamp(waveBand * causticMod * crestSurge * waveEnv, 0.0f, 1.35f);

        // Local golden impact bloom on the box perimeter wherever the passing wavefront kisses the edge
        borderWaveSurge = clamp(
            waveBand * (0.80f + 0.45f * nCaustic)
            * smoothstep(0.23f, 0.35f, totalAge)
            * (1.0f - smoothstep(0.44f, 0.59f, totalAge)),
            0.0f, 1.25f
        );

        if (sdf < 1.0f) {
            float washAlpha = clamp(pow(max(0.0f, waveBand), 1.8f) * causticMod * waveEnv * 0.22f, 0.0f, 0.27f)
                            * insideMask * masterAlpha;

            // Fixed symmetric Cartesian micro-LED lattice centered on crop frame
            float2 g = p / pitchPt;
            float2 cellIdx = round(g);
            float2 localPos = g - cellIdx;

            int ci = int(abs(cellIdx.x) + 0.5f);
            int ri = int(abs(cellIdx.y) + 0.5f);
            bool isAnchor = ((ci & 1) == 0) && ((ri & 1) == 0);

            float dotSeed = puraHash21(cellIdx);
            float twinkle = 0.85f + 0.15f * sin(totalAge * 14.0f - dist * 0.055f + dotSeed * 6.2831853f);

            float fineAct = clamp((waveField - (0.04f + 0.09f * dotSeed)) / 0.76f, 0.0f, 1.0f);
            fineAct = pow(max(0.0f, fineAct), 0.84f) * twinkle;

            // Crisp gleaming 2x architectural constellation snap-revealed behind the passing wavefront
            float passedMask = 1.0f - smoothstep(-0.55f, 0.28f, signedD);
            float rNorm = clamp(dist / halfDiag, 0.0f, 1.2f);
            float tailStart = 0.48f + 0.10f * rNorm;
            float tailEnd = 0.62f + 0.06f * rNorm;
            float radialDissolve = 1.0f - smoothstep(tailStart, max(tailStart + 0.02f, tailEnd), totalAge);
            float anchorZoomCut = 1.0f - smoothstep(0.05f, 0.34f, logProg);
            float ancSparkle = 0.84f + 0.16f * sin(totalAge * 16.0f + dotSeed * 12.56637f);
            float anchorAct = isAnchor
                ? (passedMask * radialDissolve * anchorZoomCut * ancSparkle * (0.90f + 0.10f * dotSeed))
                : 0.0f;

            // Micro-LED L2.5 squircle bead shape: dramatic swell at wave crest -> crisp diamond 2x pinpoints
            float ax = max(0.0f, abs(localPos.x));
            float ay = max(0.0f, abs(localPos.y));
            float cellD = pow(max(1e-6f, pow(ax, 2.5f) + pow(ay, 2.5f)), 0.4f);

            float fineSigma = 0.115f + 0.190f * clamp(fineAct, 0.0f, 1.0f);
            float dFine = cellD / fineSigma;
            float fineGlow = exp(-0.5f * dFine * dFine);
            float dPin = cellD / (fineSigma * 0.45f);
            float finePin = exp(-0.5f * dPin * dPin) * 0.62f;
            float fineShape = clamp(fineGlow * 0.84f + finePin, 0.0f, 1.0f);

            float dAnc = cellD / 0.170f;
            float dAncPin = cellD / 0.082f;
            float anchorShape = clamp(exp(-0.5f * dAnc * dAnc) * 0.96f + exp(-0.5f * dAncPin * dAncPin) * 0.62f, 0.0f, 1.0f);

            float fineAlphaRaw = fineShape * fineAct * 0.96f;
            float anchorAlphaRaw = anchorShape * anchorAct * 0.96f;
            float dotClip = 1.0f - smoothstep(-2.4f, -0.2f, sdf);
            float dotAlpha = clamp(max(fineAlphaRaw, anchorAlphaRaw), 0.0f, 0.97f) * dotClip * masterAlpha;

            // Jewel-bright luminous champagne-gold / white-gold crest / hot coral-rose skirt
            float crestT = exp(-0.5f * (signedD / 0.58f) * (signedD / 0.58f));
            float trailT = 1.0f - smoothstep(-1.10f, 0.10f, signedD);
            float leadT = smoothstep(0.18f, 0.95f, signedD);

            float3 dotCol = float3(1.00f, 0.84f, 0.44f);                         // Mid: luminous champagne-gold
            dotCol = mix(dotCol, float3(1.00f, 0.96f, 0.78f), crestT);           // Crest peak: sunlit white-gold
            dotCol = mix(dotCol, float3(1.00f, 0.44f, 0.54f), trailT * 0.82f);   // Trailing inner edge: hot coral-rose
            dotCol = mix(dotCol, float3(1.00f, 0.64f, 0.80f), leadT * 0.52f);    // Leading outer feather: soft rose-pearl

            // 2x constellation dots: warm champagne-gold near perimeter, diamond pearl-white in center
            float edgeWarmth = clamp(1.0f - max(0.0f, -sdf) / max(18.0f, min(halfExt.x, halfExt.y) * 0.42f), 0.0f, 1.0f);
            float3 ancCol = mix(float3(0.99f, 0.99f, 1.00f), float3(1.00f, 0.90f, 0.48f), edgeWarmth * 0.70f);
            float ancDom = clamp((anchorAlphaRaw - fineAlphaRaw) / max(1e-4f, anchorAlphaRaw + 1e-4f), 0.0f, 1.0f);
            dotCol = mix(dotCol, ancCol, ancDom);

            // White-hot pinpoint core lift
            float pinLift = finePin * clamp(fineAct, 0.0f, 1.0f) * 0.58f;
            dotCol = mix(dotCol, float3(1.0f), pinLift);

            float3 washPremult = (dotCol * float3(1.00f, 0.80f, 0.76f)) * washAlpha;
            float3 dotPremult = dotCol * dotAlpha;

            outRGB = dotPremult + washPremult * (1.0f - dotAlpha);
            outA = dotAlpha + washAlpha * (1.0f - dotAlpha);
        }
    }

    // =========================================================================
    // LAYER 2: LIVING LIQUID-GOLD / CORAL PERIMETER + ARRIVAL CASCADE + INWARD OLED BLOOM
    // =========================================================================
    float absSdf = abs(sdf);
    bool isArrival = (arrivalAge >= 0.0f);
    float arrT = isArrival ? arrivalAge : 0.0f;

    float borderHalfW = max(0.75f, styleParams.y) + 0.50f * logProg + 0.48f * borderWaveSurge;
    float outerHaloW = max(2.0f, styleParams.z) + 1.20f * logProg + 2.80f * borderWaveSurge;
    float inwardGlowW = 5.5f + 9.5f * logProg + 5.0f * borderWaveSurge;

    float3 finalRGB = outRGB;
    float finalA = outA;

    if (sdf < outerHaloW * 3.8f && sdf > -inwardGlowW * 3.6f) {
        float theta = atan2(p.y, p.x);
        float orbit = totalAge * (6.2831853f * 0.24f);
        float uAngle = (theta + 1.5707963f - orbit) / 6.2831853f;
        float3 rimRGB = puraSampleRimRGB(uAngle);

        // Dual opposing high-contrast orbiting comets separated by silky dim pearl valleys
        float aPrimary = 0.5f + 0.5f * cos(theta + 1.5707963f - orbit);
        float aSecondary = 0.5f + 0.5f * cos(theta + 1.5707963f - orbit - 2.35f);
        float cometFlow = clamp(
            0.24f + 0.76f * pow(max(0.0f, aPrimary), 1.50f)
                  + 0.32f * pow(max(0.0f, aSecondary), 2.20f),
            0.24f, 1.15f
        );

        float yNormTop = clamp((p.y + halfExt.y) / max(1.0f, 2.0f * halfExt.y), 0.0f, 1.0f);
        float presenceMask = 1.0f;

        if (!isArrival && logProg > 0.01f) {
            // Kinetic expansion: blazing top beam (+55%) with aerodynamic feathered vertical edges
            float expMid = sin(logProg * 3.1415926f);
            float topBoost = 1.0f + 0.55f * (1.0f - smoothstep(0.0f, 0.35f, yNormTop)) * logProg;
            float sideFeather = 1.0f - 0.45f * expMid * smoothstep(0.18f, 0.82f, yNormTop);
            presenceMask = topBoost * sideFeather;
        } else if (isArrival) {
            // Arrival top-down ignition cascade (0.00s -> 0.24s) with C1-continuous zero-blink base floor
            float cascadeP = smoothstep(0.0f, 0.24f, arrT);
            float cascadeEase = 1.0f - pow(max(0.0f, 1.0f - cascadeP), 2.2f);
            float reach = 0.08f + 1.12f * cascadeEase;
            float pourMask = 1.0f - smoothstep(reach - 0.16f, reach + 0.05f, yNormTop);
            float headD = (yNormTop - reach) / 0.085f;
            float pourHead = exp(-0.5f * headD * headD) * (1.0f - cascadeP) * 0.72f;
            float cornerKiss = smoothstep(0.0f, 0.05f, arrT)
                             * (1.0f - smoothstep(0.05f, 0.28f, arrT))
                             * (1.0f - smoothstep(0.0f, 0.26f, yNormTop)) * 0.42f;
            float breath = 0.92f + 0.12f * sin(arrT * 3.8f);
            float baseFloor = 0.32f * (1.0f - cascadeP);
            presenceMask = max(baseFloor, pourMask * breath) + pourHead + cornerKiss;

            // Anchor initial cascade colors: Liquid Gold (top & right) + Hot Coral (left), then flow seamlessly into orbit
            float anchorBlend = 1.0f - smoothstep(0.30f, 0.68f, arrT);
            if (anchorBlend > 0.005f) {
                float sideT = smoothstep(-halfExt.x * 0.40f, halfExt.x * 0.40f, p.x);
                float3 cascadeCol = mix(float3(1.00f, 0.38f, 0.46f), float3(1.00f, 0.87f, 0.30f), sideT);
                float topGold = 1.0f - smoothstep(0.0f, 0.16f, yNormTop);
                cascadeCol = mix(cascadeCol, float3(1.00f, 0.92f, 0.40f), topGold * 0.75f);
                rimRGB = mix(rimRGB, cascadeCol, anchorBlend);
                cometFlow = mix(cometFlow, 1.06f, anchorBlend * 0.65f);
            }
        }

        float coreLo = max(0.10f, borderHalfW - 0.45f);
        float coreHi = borderHalfW + 0.55f;
        float borderCore = 1.0f - smoothstep(coreLo, coreHi, absSdf);
        float hRatio = absSdf / outerHaloW;
        float outerHalo = exp(-0.5f * hRatio * hRatio) * (0.34f + 0.34f * borderWaveSurge);

        // Soft OLED edge bloom bleeding strictly inward inside the viewfinder glass (sdf <= 0.5)
        float inwardD = max(0.0f, -sdf);
        float inwardMask = (sdf <= 0.5f) ? 1.0f : 0.0f;
        float inwardBloom = exp(-inwardD / inwardGlowW) * inwardMask
                          * (0.14f + 0.19f * logProg + 0.17f * borderWaveSurge);

        float rimEnergy = (0.84f + 0.44f * borderWaveSurge) * cometFlow * presenceMask;
        float spec = borderCore * pow(max(0.0f, aPrimary), 2.2f) * 0.38f;
        float3 bCol = mix(rimRGB, float3(1.0f), spec);
        float borderA = clamp((borderCore * 0.96f + outerHalo + inwardBloom) * rimEnergy * masterAlpha, 0.0f, 0.98f);

        finalRGB = clamp(bCol * borderA + outRGB * (1.0f - borderA), 0.0f, 1.0f);
        finalA = clamp(borderA + outA * (1.0f - borderA), 0.0f, 1.0f);
    }

    return half4(half3(finalRGB), half(finalA));
}
