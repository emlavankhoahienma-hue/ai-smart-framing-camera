//
//  PuraAIZoomShader.metal
//  AISmartFramingCamera
//
//  60/120fps True-3D Huawei Pura 80 Ultra AI Zoom GPU Fragment Shader (MSL 3.1 / iOS 17+ SwiftUI colorEffect)
//  Forensically calibrated from 3x magnified RAW pixel analysis of 60fps 1440x2560 reference footage (202611290900):
//  - True 3D Perspective Particle Lattice (3x3 discrete cell neighborhood):
//    Every dot sits at world (Wx, Wy, Z_geom) and projects radially outward through a virtual 3D perspective
//    camera P_screen = W * (1 + k3d * Z_geom) as an unhurried multi-lobe 3D crystal dome wave rolls across
//    the crop frame (0.07s -> 0.78s inside the 1.18s Phase 1 window).
//  - Discrete Dot-by-Dot Ignition + 3D Hemisphere Shading:
//    Each dot ignites at its own cell center with staggered per-dot threshold, rendering as a shaded 3D
//    pearl sphere with wave-slope tilted normal lighting, 3D specular pinpoint highlight, and Fresnel rim sheen.
//  - True Huawei Iridescent Pearl Color System (measured from RAW screen pixels, NOT blue-stage delta):
//    Cool Ice-Lavender Pearl lead -> Blazing Warm Champagne-Pearl crest -> Luminous Orchid-Rose trail,
//    contrasting against a warm Liquid-Gold / Amber / Sunset-Coral / Orchid-Pearl perimeter glass rim.
//  - Border Impact Bloom + Crisp 2x Architectural Pearl-Star Constellation (0.62s -> 1.04s) dissolving dot-by-dot.
//  - World-Locked Optical Expansion + C1-Continuous Top-Down Liquid-Gold/Coral Arrival Cascade + Inward OLED Bloom.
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

    constexpr float3 c0 = float3(1.000f, 0.905f, 0.340f); // 0.00 Top: Electric Liquid Gold
    constexpr float3 c1 = float3(1.000f, 0.630f, 0.190f); // 0.18 Upper-Right: Rich Amber
    constexpr float3 c2 = float3(1.000f, 0.390f, 0.440f); // 0.34 Right: Hot Sunset Coral-Rose
    constexpr float3 c3 = float3(0.940f, 0.480f, 0.780f); // 0.50 Bottom-Right: Luminous Orchid-Rose
    constexpr float3 c4 = float3(0.820f, 0.865f, 1.000f); // 0.66 Bottom: Cool Lavender-Pearl
    constexpr float3 c5 = float3(0.985f, 0.980f, 1.000f); // 0.81 Left: Pure Pearl White
    constexpr float3 c6 = float3(1.000f, 0.825f, 0.390f); // 0.92 Upper-Left: Warm Honey Gold

    if (u < 0.18f) {
        return mix(c0, c1, smoothstep(0.00f, 0.18f, u));
    } else if (u < 0.34f) {
        return mix(c1, c2, smoothstep(0.18f, 0.34f, u));
    } else if (u < 0.50f) {
        return mix(c2, c3, smoothstep(0.34f, 0.50f, u));
    } else if (u < 0.66f) {
        return mix(c3, c4, smoothstep(0.50f, 0.66f, u));
    } else if (u < 0.81f) {
        return mix(c4, c5, smoothstep(0.66f, 0.81f, u));
    } else if (u < 0.92f) {
        return mix(c5, c6, smoothstep(0.81f, 0.92f, u));
    } else {
        return mix(c6, c0, smoothstep(0.92f, 1.00f, u));
    }
}

struct PuraWave3DSample {
    float zGeom;     // Smooth C2 geometric 3D dome elevation (zero random jitter -> silky curved fabric)
    float zLit;      // Caustic & crescent-modulated luminous wave intensity
    float signedD;   // Signed normalized distance to wave crest (+ ahead/leading, - behind/trailing)
    float waveBand;  // Pure Gaussian ridge envelope
    float dist;      // Distance from offset ignition origin
    float nCaustic;  // Secondary caustic modulation for rim bloom
};

static inline PuraWave3DSample puraEval3DWave(
    float2 wPos,
    float2 halfExt,
    float halfDiag,
    float totalAge,
    float logProg
) {
    float2 op = wPos - float2(halfExt.x * 0.04f, halfExt.y * 0.06f);
    float dist = length(op);
    float ang = atan2(op.y, op.x);

    // Unhurried Huawei 3D sweep: 0.07s -> 0.73s (0.66s majestic wave travel inside the 1.18s Phase 1 window)
    float waveT = max(0.0f, (totalAge - 0.07f) / 0.66f);
    float easeW = waveT * (0.84f + 0.16f * min(1.0f, waveT));
    float rWave = halfDiag * (0.03f + 1.12f * easeW);
    float bandSigma = max(10.0f, halfDiag * (0.142f + 0.042f * min(1.0f, waveT)));

    float nScale = 2.3f / max(36.0f, halfDiag);
    float nWarp = puraFbm2(wPos * nScale + float2(3.1f, -1.7f + totalAge * 0.45f)) - 0.5f;
    float lobe = 0.12f * cos(2.0f * ang - 1.05f + totalAge * 0.42f)
               + 0.07f * sin(3.0f * ang + 0.55f);
    float warpedDist = dist + (nWarp * 0.25f + lobe) * halfDiag;

    float signedD = (warpedDist - rWave) / bandSigma;
    float sigmaSide = (signedD >= 0.0f) ? 0.78f : 0.92f;
    float normSD = signedD / sigmaSide;
    float waveBand = exp(-0.5f * normSD * normSD);

    float nCaustic = puraFbm2(wPos * (nScale * 1.45f) + float2(-4.2f + totalAge * 0.32f, 2.7f));
    float crescent = 0.76f + 0.40f * (0.5f + 0.5f * cos(ang - 0.55f - totalAge * 1.05f));
    float caustic = (0.78f + 0.34f * nCaustic) * crescent;

    float env = smoothstep(0.05f, 0.16f, totalAge)
              * (1.0f - smoothstep(0.68f, 0.86f, totalAge))
              * (1.0f - smoothstep(0.05f, 0.30f, logProg));

    PuraWave3DSample s;
    s.zGeom = clamp(waveBand * env, 0.0f, 1.0f);
    s.zLit = clamp(waveBand * caustic * env, 0.0f, 1.30f);
    s.signedD = signedD;
    s.waveBand = waveBand;
    s.dist = dist;
    s.nCaustic = nCaustic;
    return s;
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

    float appear = smoothstep(0.0f, 0.12f, totalAge);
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
    bool layer1Active = (totalAge > 0.03f && totalAge < 1.16f && logProg < 0.32f);

    // 120fps fast-path: skip deep interior pixels completely once 3D dot choreography finishes
    float maxInwardCull = (5.5f + 9.5f * logProg) * 3.8f + 2.0f;
    if (!layer1Active && (sdf > haloMargin || sdf < -maxInwardCull)) {
        return half4(0.0h);
    }

    float halfDiag = max(16.0f, length(halfExt));

    float3 outRGB = float3(0.0f);
    float outA = 0.0f;
    float borderWaveSurge = 0.0f;

    // =========================================================================
    // LAYER 1: TRUE 3D PERSPECTIVE DISCRETE PEARL LATTICE -> 2X CONSTELLATION SNAP
    // Unhurried Huawei timing inside 1.18s Phase 1 (0.62s preview + 0.56s optical lead-in)
    // =========================================================================
    if (layer1Active && sdf < 14.0f) {
        PuraWave3DSample pxWave = puraEval3DWave(p, halfExt, halfDiag, totalAge, logProg);

        // Local golden impact bloom on the box perimeter wherever the 3D ridge kisses the edge (0.42s -> 0.98s)
        borderWaveSurge = clamp(
            pxWave.waveBand * (0.80f + 0.42f * pxWave.nCaustic)
            * smoothstep(0.42f, 0.62f, totalAge)
            * (1.0f - smoothstep(0.76f, 0.98f, totalAge)),
            0.0f, 1.25f
        );

        if (sdf < 1.0f) {
            float insideMask = 1.0f - smoothstep(-1.0f, 0.8f, sdf);
            float pitchPt = max(3.6f, styleParams.x);

            // Ethereal lavender-pearl / orchid-rose volumetric mist suspended under the lifted 3D ridge
            float washAlpha = clamp(pow(max(0.0f, pxWave.waveBand), 1.9f) * pxWave.zLit * 0.18f, 0.0f, 0.23f)
                            * insideMask * masterAlpha;
            float crestPx = exp(-0.5f * (pxWave.signedD / 0.60f) * (pxWave.signedD / 0.60f));
            float trailPx = 1.0f - smoothstep(-1.10f, 0.15f, pxWave.signedD);
            float3 washCol = mix(float3(0.88f, 0.80f, 1.00f), float3(1.00f, 0.90f, 0.92f), crestPx);
            washCol = mix(washCol, float3(1.00f, 0.52f, 0.72f), trailPx * 0.60f);

            // Inverse-project screen coordinate to locate candidate 3x3 world cells cleanly at 120fps
            constexpr float k3d = 0.050f;
            float invScale = 1.0f / (1.0f + k3d * pxWave.zGeom);
            float2 baseCell = round((p * invScale) / pitchPt);

            float3 accRGB = float3(0.0f);
            float accA = 0.0f;
            float dotClip = 1.0f - smoothstep(-2.4f, -0.2f, sdf);
            float ancZoomCut = 1.0f - smoothstep(0.04f, 0.28f, logProg);

            // 3D studio key light (upper-right-front) for physical pearl sphere shading
            constexpr float3 lightDir = float3(0.32f, -0.42f, 0.85f);

            for (int dy = -1; dy <= 1; ++dy) {
                for (int dx = -1; dx <= 1; ++dx) {
                    float2 cellIdx = baseCell + float2(float(dx), float(dy));
                    float2 wPos = cellIdx * pitchPt;

                    float wSdf = puraRoundedRectSDF(wPos, halfExt, cornerR);
                    if (wSdf >= -1.2f) {
                        continue;
                    }

                    int ci = int(abs(cellIdx.x) + 0.5f);
                    int ri = int(abs(cellIdx.y) + 0.5f);
                    bool isAnchor = ((ci & 1) == 0) && ((ri & 1) == 0);
                    float dotSeed = puraHash21(cellIdx);

                    PuraWave3DSample dWave = puraEval3DWave(wPos, halfExt, halfDiag, totalAge, logProg);

                    // 2x architectural pearl-star constellation revealed behind passing 3D ridge,
                    // holding cleanly then dissolving DOT-BY-DOT center-outward (0.82s -> 1.10s)
                    float passedMask = 1.0f - smoothstep(-0.45f, 0.25f, dWave.signedD);
                    float rNorm = clamp(dWave.dist / halfDiag, 0.0f, 1.2f);
                    float tDiss0 = 0.82f + 0.14f * rNorm + (dotSeed - 0.5f) * 0.08f;
                    float ancDiss = 1.0f - smoothstep(tDiss0, tDiss0 + 0.14f, totalAge);
                    float ancTwink = 0.82f + 0.18f * sin(totalAge * 13.0f + dotSeed * 12.56637f);
                    float ancAct = isAnchor
                        ? (passedMask * ancDiss * ancZoomCut * ancTwink * (0.90f + 0.10f * dotSeed))
                        : 0.0f;

                    // Discrete dot-by-dot ignition pop evaluated strictly at each cell center
                    float dotThr = 0.05f + 0.14f * dotSeed;
                    float fineAct = clamp((dWave.zLit - dotThr) / 0.68f, 0.0f, 1.0f);
                    fineAct = pow(max(0.0f, fineAct), 0.74f)
                            * (0.88f + 0.12f * sin(totalAge * 11.0f - dWave.dist * 0.04f + dotSeed * 6.2831853f));

                    float act = max(fineAct, ancAct * 0.95f);
                    if (act <= 0.008f) {
                        continue;
                    }

                    // Smooth C2 3D perspective projection (rows & cols bend as ONE silky 3D crystal fabric)
                    float zElevGeom = max(dWave.zGeom, ancAct * 0.12f);
                    float2 sPos = wPos * (1.0f + k3d * zElevGeom);
                    float2 dv = p - sPos;
                    float dDistSq = dot(dv, dv);

                    bool ancDom = (ancAct > fineAct);
                    float rBead = ancDom
                        ? (0.90f * (0.72f + 0.28f * ancAct))
                        : ((0.64f + 0.82f * fineAct) * (1.0f + 0.12f * dWave.zGeom));
                    float rSafe = max(0.25f, rBead);
                    float maxReach = rSafe * 2.55f;
                    if (dDistSq > maxReach * maxReach) {
                        continue;
                    }

                    float dDist = sqrt(dDistSq);
                    float uNorm = dDist / rSafe;

                    // Physical 3D pearl hemisphere body + soft translucent halo
                    float sphereBody = 1.0f - smoothstep(0.55f, 1.06f, uNorm);
                    float haloRatio = uNorm / 0.84f;
                    float sphereHalo = exp(-0.5f * haloRatio * haloRatio) * (0.46f + 0.26f * dWave.zGeom);

                    // 3D sphere normal tilted by radial wave slope -> genuine 3D directional lighting & specular highlight
                    float2 nXY = clamp(dv / rSafe, float2(-1.0f), float2(1.0f));
                    float nZ = sqrt(max(0.0f, 1.0f - min(1.0f, dot(nXY, nXY))));
                    float tilt = clamp(-dWave.signedD * 0.36f, -0.45f, 0.45f) * fineAct;
                    float2 radU = wPos / max(1.0f, dWave.dist);
                    float3 nTilted = normalize(float3(nXY + radU * tilt, nZ + 1e-4f));
                    float nDotL = clamp(dot(nTilted, lightDir), 0.0f, 1.0f);
                    float spec3D = pow(nDotL, 7.0f) * sphereBody * (0.55f + 0.45f * dWave.zGeom);
                    float fresnel = pow(max(0.0f, 1.0f - nZ), 2.2f) * sphereBody * 0.36f * fineAct;

                    float beadShape = clamp(
                        sphereBody * (0.68f + 0.32f * nDotL) + sphereHalo * 0.44f + spec3D * 0.56f,
                        0.0f, 1.0f
                    );
                    float beadA = clamp(beadShape * act * 0.96f, 0.0f, 0.97f) * dotClip * masterAlpha;

                    // True Huawei Pura 80 Ultra Iridescent Pearl Color System (from 3x RAW screen pixels):
                    float3 dCol;
                    if (ancDom) {
                        float edgeWarm = clamp(1.0f - max(0.0f, -wSdf) / max(18.0f, min(halfExt.x, halfExt.y) * 0.35f), 0.0f, 1.0f);
                        dCol = mix(float3(0.98f, 0.97f, 1.00f), float3(1.00f, 0.90f, 0.62f), edgeWarm * 0.45f);
                    } else {
                        float leadT = smoothstep(0.12f, 0.95f, dWave.signedD);
                        float crestT = exp(-0.5f * (dWave.signedD / 0.58f) * (dWave.signedD / 0.58f));
                        float trailT = 1.0f - smoothstep(-1.12f, 0.14f, dWave.signedD);

                        dCol = float3(0.98f, 0.88f, 0.99f);                           // Soft Orchid-Pearl base
                        dCol = mix(dCol, float3(0.82f, 0.85f, 1.00f), leadT * 0.82f); // Leading slope: Cool Ice-Lavender
                        dCol = mix(dCol, float3(1.00f, 0.95f, 0.84f), crestT * 0.92f);// 3D Peak: Warm Champagne-Pearl
                        dCol = mix(dCol, float3(1.00f, 0.52f, 0.74f), trailT * 0.86f);// Trailing slope: Orchid-Rose
                        dCol = mix(dCol, float3(1.00f, 0.78f, 0.54f), fresnel);       // 3D Fresnel rose-gold rim sheen
                    }
                    dCol = clamp(dCol + float3(spec3D * 0.55f), 0.0f, 1.0f);

                    // Smooth non-clipping 3D particle accumulation across overlapping halos
                    float newA = 1.0f - (1.0f - accA) * (1.0f - beadA);
                    accRGB = clamp(accRGB * (1.0f - beadA * 0.65f) + dCol * beadA, 0.0f, 1.0f);
                    accA = clamp(newA, 0.0f, 0.98f);
                }
            }

            outRGB = clamp(accRGB + (washCol * washAlpha) * (1.0f - accA), 0.0f, 1.0f);
            outA = clamp(accA + washAlpha * (1.0f - accA), 0.0f, 1.0f);
        }
    }

    // =========================================================================
    // LAYER 2: LIQUID-GOLD / SUNSET-CORAL / ORCHID-PEARL PERIMETER + ARRIVAL CASCADE + INWARD BLOOM
    // =========================================================================
    float absSdf = abs(sdf);
    bool isArrival = (arrivalAge >= 0.0f);
    float arrT = isArrival ? arrivalAge : 0.0f;

    float borderHalfW = max(0.75f, styleParams.y) + 0.50f * logProg + 0.50f * borderWaveSurge;
    float outerHaloW = max(2.0f, styleParams.z) + 1.20f * logProg + 3.00f * borderWaveSurge;
    float inwardGlowW = 5.5f + 9.5f * logProg + 5.5f * borderWaveSurge;

    float3 finalRGB = outRGB;
    float finalA = outA;

    if (sdf < outerHaloW * 3.8f && sdf > -inwardGlowW * 3.6f) {
        float theta = atan2(p.y, p.x);
        float orbit = totalAge * (6.2831853f * 0.19f);
        float uAngle = (theta + 1.5707963f - orbit) / 6.2831853f;
        float3 rimRGB = puraSampleRimRGB(uAngle);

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
            float expMid = sin(logProg * 3.1415926f);
            float topBoost = 1.0f + 0.55f * (1.0f - smoothstep(0.0f, 0.35f, yNormTop)) * logProg;
            float sideFeather = 1.0f - 0.45f * expMid * smoothstep(0.18f, 0.82f, yNormTop);
            presenceMask = topBoost * sideFeather;
        } else if (isArrival) {
            // Unhurried 0.32s liquid-gold & coral-rose top-down ignition cascade with C1-continuous zero-blink base
            float cascadeP = smoothstep(0.0f, 0.32f, arrT);
            float cascadeEase = 1.0f - pow(max(0.0f, 1.0f - cascadeP), 2.2f);
            float reach = 0.08f + 1.12f * cascadeEase;
            float pourMask = 1.0f - smoothstep(reach - 0.16f, reach + 0.05f, yNormTop);
            float headD = (yNormTop - reach) / 0.085f;
            float pourHead = exp(-0.5f * headD * headD) * (1.0f - cascadeP) * 0.72f;
            float cornerKiss = smoothstep(0.0f, 0.06f, arrT)
                             * (1.0f - smoothstep(0.06f, 0.34f, arrT))
                             * (1.0f - smoothstep(0.0f, 0.26f, yNormTop)) * 0.42f;
            float breath = 0.92f + 0.12f * sin(arrT * 3.2f);
            float baseFloor = 0.32f * (1.0f - cascadeP);
            presenceMask = max(baseFloor, pourMask * breath) + pourHead + cornerKiss;

            float anchorBlend = 1.0f - smoothstep(0.38f, 0.80f, arrT);
            if (anchorBlend > 0.005f) {
                float sideT = smoothstep(-halfExt.x * 0.40f, halfExt.x * 0.40f, p.x);
                float3 cascadeCol = mix(float3(1.00f, 0.40f, 0.52f), float3(1.00f, 0.88f, 0.32f), sideT);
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
        float outerHalo = exp(-0.5f * hRatio * hRatio) * (0.34f + 0.36f * borderWaveSurge);

        float inwardD = max(0.0f, -sdf);
        float inwardMask = (sdf <= 0.5f) ? 1.0f : 0.0f;
        float inwardBloom = exp(-inwardD / inwardGlowW) * inwardMask
                          * (0.14f + 0.19f * logProg + 0.18f * borderWaveSurge);

        float rimEnergy = (0.84f + 0.46f * borderWaveSurge) * cometFlow * presenceMask;
        float spec = borderCore * pow(max(0.0f, aPrimary), 2.2f) * 0.38f;
        float3 bCol = mix(rimRGB, float3(1.0f), spec);
        float borderA = clamp((borderCore * 0.96f + outerHalo + inwardBloom) * rimEnergy * masterAlpha, 0.0f, 0.98f);

        finalRGB = clamp(bCol * borderA + outRGB * (1.0f - borderA), 0.0f, 1.0f);
        finalA = clamp(borderA + outA * (1.0f - borderA), 0.0f, 1.0f);
    }

    return half4(half3(finalRGB), half(finalA));
}
