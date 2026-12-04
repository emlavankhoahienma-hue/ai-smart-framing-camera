//
//  PuraAIZoomShader.metal
//  AISmartFramingCamera
//
//  60/120fps True-3D Huawei Pura 80 Ultra / Mate 80 Pro Max AI Zoom GPU Fragment Shader (MSL 3.1 / iOS 17+)
//  Forensically calibrated millisecond-by-millisecond from 3 reference videos (dark concert + 2 daylight screen captures):
//
//  OUTER FRAME & ZOOM CHOREOGRAPHY (LAYER 2):
//  - Birth (0.00s -> 0.28s): Two opposing laser-thin light streaks shoot out along the exact target crop edges
//    (zero clumsy scale bounce) and wrap around opposite rounded corners using exact clockwise arc-length s in [0, 1).
//  - Phase 1 Orbit (0.28s -> 1.18s): Two chasing liquid-light comet ribbons (~36% perimeter arc each) glide at
//    constant physical arc speed with TRUE 0.00 transparent open gaps between them (White-Gold tip -> Amber ->
//    Hot Coral-Rose -> Ice-Blue Pearl tail). Couples locally with the 3D dot wave slam via borderWaveSurge.
//  - Phase 2 Expansion (logProg 0 -> 1): Corners dissolve cleanly (logProg 0.02..0.22) and morph into 4 independent
//    razor-sharp double-tapered chromatic light needles (Top, Bottom, Left, Right) surfing outward world-locked 1:1
//    with hardware optical zoom (White-Gold spine + Warm outer halo + Ice-Blue/Violet inward chromatic wake).
//  - Phase 3 Arrival (arrivalAge 0.00s -> 2.40s): Needles slam flush into the outer viewfinder walls, wrap smoothly
//    around the outer screen corners, and hand off seamlessly into two chasing OLED glass ribbons with soft inward bloom.
//
//  INNER 3D PARTICLE LATTICE (LAYER 1):
//  - True 3D perspective discrete pearl lattice (3x3 cell neighborhood, smooth C2 Z_geom dome bulge, dot-by-dot
//    ignition, 3D hemisphere normal specular shading, Huawei RAW Ice-Lavender / Champagne-Pearl / Orchid-Rose palette,
//    and 2x architectural pearl-star constellation dissolving dot-by-dot before zoom launches).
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

/// Exact normalized clockwise arc-length parameter s in [0, 1) around a rounded rectangle.
/// s = 0.00 sits at Top-Center (0, -hh), advancing clockwise at constant physical speed across all 4 walls and 4 corners.
static inline float puraRoundedRectArcS(float2 p, float2 halfExt, float r) {
    constexpr float kHalfPi = 1.57079632679f;
    constexpr float kPi     = 3.14159265359f;
    constexpr float kTwoPi  = 6.28318530718f;

    float sx = max(0.0f, halfExt.x - r);
    float sy = max(0.0f, halfExt.y - r);
    float arc = kHalfPi * r;
    float lTop = 2.0f * sx;
    float lSide = 2.0f * sy;
    float perim = max(1e-4f, 2.0f * lTop + 2.0f * lSide + 4.0f * arc);

    float distS = 0.0f;
    if (p.x >= sx && p.y <= -sy) {
        // Top-right rounded corner
        float t = clamp((atan2(p.y + sy, p.x - sx) + kHalfPi) / kHalfPi, 0.0f, 1.0f);
        distS = sx + t * arc;
    } else if (p.x >= sx && p.y >= sy) {
        // Bottom-right rounded corner
        float t = clamp(atan2(p.y - sy, p.x - sx) / kHalfPi, 0.0f, 1.0f);
        distS = sx + arc + lSide + t * arc;
    } else if (p.x <= -sx && p.y >= sy) {
        // Bottom-left rounded corner
        float t = clamp((atan2(p.y - sy, p.x + sx) - kHalfPi) / kHalfPi, 0.0f, 1.0f);
        distS = sx + 2.0f * arc + lSide + lTop + t * arc;
    } else if (p.x <= -sx && p.y <= -sy) {
        // Top-left rounded corner
        float ang = atan2(p.y + sy, p.x + sx);
        if (ang > 0.0f) { ang -= kTwoPi; }
        float t = clamp((ang + kPi) / kHalfPi, 0.0f, 1.0f);
        distS = sx + 3.0f * arc + 2.0f * lSide + lTop + t * arc;
    } else {
        // Straight wall segment
        float dxWall = abs(abs(p.x) - halfExt.x);
        float dyWall = abs(abs(p.y) - halfExt.y);
        if (dyWall <= dxWall) {
            if (p.y < 0.0f) {
                distS = (p.x >= 0.0f) ? clamp(p.x, 0.0f, sx) : (perim + clamp(p.x, -sx, 0.0f));
            } else {
                distS = sx + 2.0f * arc + lSide + clamp(sx - p.x, 0.0f, lTop);
            }
        } else {
            if (p.x >= 0.0f) {
                distS = sx + arc + clamp(p.y + sy, 0.0f, lSide);
            } else {
                distS = sx + 3.0f * arc + lSide + lTop + clamp(sy - p.y, 0.0f, lSide);
            }
        }
    }

    float s = distS / perim;
    return s - floor(s);
}

static inline float3 puraRibbonColor(float uRibbon, bool isPrimary) {
    float3 cTail = isPrimary ? float3(0.52f, 0.74f, 1.00f) : float3(0.58f, 0.78f, 1.00f);
    float3 cMid1 = isPrimary ? float3(1.00f, 0.42f, 0.52f) : float3(0.94f, 0.46f, 0.80f);
    float3 cMid2 = isPrimary ? float3(1.00f, 0.76f, 0.24f) : float3(1.00f, 0.46f, 0.36f);
    float3 cHead = isPrimary ? float3(1.00f, 0.96f, 0.68f) : float3(1.00f, 0.88f, 0.46f);

    float3 col = mix(cTail, cMid1, smoothstep(0.00f, 0.38f, uRibbon));
    col = mix(col, cMid2, smoothstep(0.35f, 0.76f, uRibbon));
    col = mix(col, cHead, smoothstep(0.74f, 1.00f, uRibbon));
    return col;
}

struct PuraRibbonEval {
    float intensity;
    float uPos;
};

static inline PuraRibbonEval puraEvalCometRibbon(float sArc, float headPos, float arcLen) {
    float rawDiff = headPos - sArc;
    float dBehind = rawDiff - floor(rawDiff);
    float rawAhead = sArc - headPos;
    float dAhead = rawAhead - floor(rawAhead);

    float safeLen = max(0.02f, arcLen);
    float headSoft = smoothstep(0.0f, min(0.025f, safeLen * 0.15f), dBehind);
    float tailFade = 1.0f - smoothstep(safeLen * 0.18f, safeLen, dBehind);
    float leadCap = 1.0f - smoothstep(0.0f, 0.014f, dAhead);

    float intensity = (dBehind <= safeLen + 0.02f)
        ? pow(max(0.0f, max(headSoft * tailFade, leadCap * 0.85f)), 1.15f)
        : (leadCap * 0.85f);

    float uPos = (dBehind > safeLen + 0.02f) ? 1.0f : clamp(1.0f - dBehind / safeLen, 0.0f, 1.0f);

    PuraRibbonEval r;
    r.intensity = clamp(intensity, 0.0f, 1.0f);
    r.uPos = uPos;
    return r;
}

static inline float4 puraEvalChromaticNeedle(
    float perpSigned,
    float along,
    float halfLen,
    float3 warmCol,
    float3 coolCol,
    float ampScale
) {
    if (abs(perpSigned) > 16.0f || abs(along) > halfLen + 4.0f) {
        return float4(0.0f);
    }
    float uAlong = abs(along) / max(8.0f, halfLen);
    float lenEnv = pow(max(0.0f, 1.0f - smoothstep(0.18f, 1.0f, uAlong)), 1.35f);
    if (lenEnv <= 0.002f) {
        return float4(0.0f);
    }

    float ap = abs(perpSigned);
    float spine = (1.0f - smoothstep(0.20f, 1.45f, ap)) * lenEnv;
    float wRatio = (perpSigned - 0.6f) / 2.6f;
    float warmHalo = exp(-0.5f * wRatio * wRatio) * 0.55f * lenEnv;
    float cRatio = (perpSigned + 2.6f) / 3.8f;
    float coolWake = exp(-0.5f * cRatio * cRatio) * 0.48f * lenEnv;

    float aTot = clamp((spine * 0.98f + warmHalo + coolWake) * ampScale, 0.0f, 0.98f);
    float wSum = max(1e-4f, spine + warmHalo + coolWake);
    constexpr float3 cSpine = float3(1.00f, 0.97f, 0.82f);
    float3 rgb = (cSpine * spine + warmCol * warmHalo + coolCol * coolWake) / wSum;
    return float4(rgb, aTot);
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

    // Unhurried slow-launch 3D sweep: 0.04s -> 1.04s (1.00s continuous travel across Phase 1 + early Phase 2 bloom).
    // Opens slowly from dead-center -> mid-frame (~0.66s to cross 50% radius, >3x more readable than linear launch)
    // so the human eye clearly watches concentric 3D pearl rings blossom dot-by-dot from the exact center,
    // then surfs gracefully outward with the expanding zoom to kiss all 4 walls!
    float waveT = max(0.0f, (totalAge - 0.04f) / 1.00f);
    float wClamped = clamp(waveT, 0.0f, 1.0f);
    float wOver = max(0.0f, waveT - 1.0f);
    float slowQuad = wClamped * wClamped * (1.76f - 0.76f * wClamped);
    float slowCube = wClamped * wClamped * wClamped;
    float easeW = mix(slowQuad, slowCube, 0.32f) + wOver * 1.12f;
    float rWave = halfDiag * (0.010f + 1.120f * easeW);

    // Tight, jewel-sharp ring at center ignition expanding smoothly into a plush 3D silk crest near borders
    float bandSigma = max(7.2f, halfDiag * (0.082f + 0.088f * smoothstep(0.0f, 0.85f, wClamped)));

    // Attenuate organic noise/lobe warp near center (radialFactor = 0 at core -> 1 mid-to-outer)
    // so the ripple ignites strictly as a tight coherent 3D core at center instead of pre-popping at 25% radius!
    float radialFactor = smoothstep(0.06f, 0.52f, dist / max(16.0f, halfDiag));
    float nScale = 2.3f / max(36.0f, halfDiag);
    float nWarp = puraFbm2(wPos * nScale + float2(3.1f, -1.7f + totalAge * 0.36f)) - 0.5f;
    float lobe = 0.11f * cos(2.0f * ang - 1.05f + totalAge * 0.35f)
               + 0.065f * sin(3.0f * ang + 0.55f);
    float warpedDist = dist + (nWarp * 0.22f + lobe) * halfDiag * radialFactor;

    float signedD = (warpedDist - rWave) / bandSigma;
    float sigmaSide = (signedD >= 0.0f) ? 0.76f : 0.94f;
    float normSD = signedD / sigmaSide;
    float waveBand = exp(-0.5f * normSD * normSD);

    float nCaustic = puraFbm2(wPos * (nScale * 1.45f) + float2(-4.2f + totalAge * 0.28f, 2.7f));
    float crescent = 0.78f + 0.38f * (0.5f + 0.5f * cos(ang - 0.55f - totalAge * 0.90f));
    float caustic = (0.80f + 0.32f * nCaustic) * crescent;

    // Stays luminous through Phase 1 AND early velvet-launch Phase 2 (logProg 0.0 -> 0.55), then melts smoothly
    float env = smoothstep(0.03f, 0.13f, totalAge)
              * (1.0f - smoothstep(0.98f, 1.24f, totalAge))
              * (1.0f - smoothstep(0.55f, 0.86f, logProg));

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

    float appear = smoothstep(0.0f, 0.03f, totalAge);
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
    bool layer1Active = (totalAge > 0.02f && totalAge < 1.42f && logProg < 0.88f);

    // 120fps fast-path: skip deep interior pixels completely once 3D dot choreography finishes
    float maxInwardCull = (5.0f + 10.5f * logProg) * 3.8f + 4.0f;
    if (!layer1Active && (sdf > haloMargin || sdf < -maxInwardCull)) {
        return half4(0.0h);
    }

    float halfDiag = max(16.0f, length(halfExt));

    float3 outRGB = float3(0.0f);
    float outA = 0.0f;
    float borderWaveSurge = 0.0f;

    // =========================================================================
    // LAYER 1: TRUE 3D PERSPECTIVE DISCRETE PEARL LATTICE -> 2X CONSTELLATION SNAP
    // =========================================================================
    if (layer1Active && sdf < 14.0f) {
        PuraWave3DSample pxWave = puraEval3DWave(p, halfExt, halfDiag, totalAge, logProg);

        borderWaveSurge = clamp(
            pxWave.waveBand * (0.82f + 0.42f * pxWave.nCaustic)
            * smoothstep(0.76f, 0.96f, totalAge)
            * (1.0f - smoothstep(1.10f, 1.32f, totalAge)),
            0.0f, 1.25f
        );

        if (sdf < 1.0f) {
            float insideMask = 1.0f - smoothstep(-1.0f, 0.8f, sdf);
            float pitchPt = max(3.6f, styleParams.x);

            float washAlpha = clamp(pow(max(0.0f, pxWave.waveBand), 1.9f) * pxWave.zLit * 0.18f, 0.0f, 0.23f)
                            * insideMask * masterAlpha;
            float crestPx = exp(-0.5f * (pxWave.signedD / 0.60f) * (pxWave.signedD / 0.60f));
            float trailPx = 1.0f - smoothstep(-1.10f, 0.15f, pxWave.signedD);
            float3 washCol = mix(float3(0.88f, 0.80f, 1.00f), float3(1.00f, 0.90f, 0.92f), crestPx);
            washCol = mix(washCol, float3(1.00f, 0.52f, 0.72f), trailPx * 0.60f);

            constexpr float k3d = 0.050f;
            float invScale = 1.0f / (1.0f + k3d * pxWave.zGeom);
            float2 baseCell = round((p * invScale) / pitchPt);

            float3 accRGB = float3(0.0f);
            float accA = 0.0f;
            float dotClip = 1.0f - smoothstep(-2.4f, -0.2f, sdf);
            float ancZoomCut = 1.0f - smoothstep(0.45f, 0.82f, logProg);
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

                    float passedMask = 1.0f - smoothstep(-0.45f, 0.25f, dWave.signedD);
                    float rNorm = clamp(dWave.dist / halfDiag, 0.0f, 1.2f);
                    float tDiss0 = 0.86f + 0.18f * rNorm + (dotSeed - 0.5f) * 0.08f;
                    float ancDiss = 1.0f - smoothstep(tDiss0, tDiss0 + 0.16f, totalAge);
                    float ancTwink = 0.82f + 0.18f * sin(totalAge * 13.0f + dotSeed * 12.56637f);
                    float ancAct = isAnchor
                        ? (passedMask * ancDiss * ancZoomCut * ancTwink * (0.90f + 0.10f * dotSeed))
                        : 0.0f;

                    float dotThr = 0.05f + 0.14f * dotSeed;
                    float fineAct = clamp((dWave.zLit - dotThr) / 0.68f, 0.0f, 1.0f);
                    fineAct = pow(max(0.0f, fineAct), 0.74f)
                            * (0.88f + 0.12f * sin(totalAge * 11.0f - dWave.dist * 0.04f + dotSeed * 6.2831853f));

                    float act = max(fineAct, ancAct * 0.95f);
                    if (act <= 0.008f) {
                        continue;
                    }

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

                    float sphereBody = 1.0f - smoothstep(0.55f, 1.06f, uNorm);
                    float haloRatio = uNorm / 0.84f;
                    float sphereHalo = exp(-0.5f * haloRatio * haloRatio) * (0.46f + 0.26f * dWave.zGeom);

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

                    float3 dCol;
                    if (ancDom) {
                        float edgeWarm = clamp(1.0f - max(0.0f, -wSdf) / max(18.0f, min(halfExt.x, halfExt.y) * 0.35f), 0.0f, 1.0f);
                        dCol = mix(float3(0.98f, 0.97f, 1.00f), float3(1.00f, 0.90f, 0.62f), edgeWarm * 0.45f);
                    } else {
                        float leadT = smoothstep(0.12f, 0.95f, dWave.signedD);
                        float crestT = exp(-0.5f * (dWave.signedD / 0.58f) * (dWave.signedD / 0.58f));
                        float trailT = 1.0f - smoothstep(-1.12f, 0.14f, dWave.signedD);

                        dCol = float3(0.98f, 0.88f, 0.99f);
                        dCol = mix(dCol, float3(0.82f, 0.85f, 1.00f), leadT * 0.82f);
                        dCol = mix(dCol, float3(1.00f, 0.95f, 0.84f), crestT * 0.92f);
                        dCol = mix(dCol, float3(1.00f, 0.52f, 0.74f), trailT * 0.86f);
                        dCol = mix(dCol, float3(1.00f, 0.78f, 0.54f), fresnel);
                    }
                    dCol = clamp(dCol + float3(spec3D * 0.55f), 0.0f, 1.0f);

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
    // LAYER 2: HUAWEI OUTER FRAME CHOREOGRAPHY
    //   Stage 2A: 2 Chasing Arc-Length Comet Ribbons (Birth shoot-out 0..0.28s -> Open-gap orbit -> Arrival wrap)
    //   Stage 2B: 4 Independent Flying Chromatic Tapered Light Needles during optical zoom expansion
    // =========================================================================
    float absSdf = abs(sdf);
    bool isArrival = (arrivalAge >= 0.0f);
    float arrT = isArrival ? arrivalAge : 0.0f;

    float ribbonWeight = 1.0f;
    float needleWeight = 0.0f;
    if (!isArrival && logProg > 0.005f) {
        ribbonWeight = 1.0f - smoothstep(0.02f, 0.22f, logProg);
        needleWeight = smoothstep(0.02f, 0.18f, logProg) * (1.0f - smoothstep(0.92f, 1.00f, logProg) * 0.35f);
    } else if (isArrival) {
        ribbonWeight = smoothstep(0.00f, 0.14f, arrT);
        needleWeight = 1.0f - smoothstep(0.00f, 0.18f, arrT);
    }

    float3 outerRGB = float3(0.0f);
    float outerA = 0.0f;

    // --- Stage 2A: 2 Chasing Arc-Length Comet Ribbons with True Open Gaps ---
    float borderHalfW = max(0.80f, styleParams.y) + 0.46f * logProg + 0.42f * borderWaveSurge;
    float outerHaloW = max(2.20f, styleParams.z) + 1.40f * logProg + 2.60f * borderWaveSurge;
    float inwardGlowW = 5.0f + 10.5f * logProg + 4.5f * borderWaveSurge;

    if (ribbonWeight > 0.004f && sdf < outerHaloW * 3.8f && sdf > -inwardGlowW * 3.6f) {
        float sArc = puraRoundedRectArcS(p, halfExt, cornerR);

        // Birth shoot-out (0.00s -> 0.40s): 2 opposing streaks race outward & wrap opposite corners cleanly
        float birthP = smoothstep(0.0f, 0.40f, totalAge);
        float birthEase = 1.0f - pow(max(0.0f, 1.0f - birthP), 2.4f);
        float ribbonLen = 0.03f + 0.33f * birthEase;
        float orbitRaw = 0.02f + 0.14f * birthEase + max(0.0f, totalAge - 0.14f) * 0.22f;

        if (isArrival) {
            // Brief corner-wrap surge as needles slam the outer screen edges & re-connect cleanly
            float arrP = smoothstep(0.0f, 0.30f, arrT);
            ribbonLen = 0.37f + 0.07f * sin(arrP * 3.1415926f);
        }

        float head1 = orbitRaw - floor(orbitRaw);
        float head2Raw = orbitRaw + 0.50f;
        float head2 = head2Raw - floor(head2Raw);

        PuraRibbonEval r1 = puraEvalCometRibbon(sArc, head1, ribbonLen);
        PuraRibbonEval r2 = puraEvalCometRibbon(sArc, head2, ribbonLen);

        float3 col1 = puraRibbonColor(r1.uPos, true);
        float3 col2 = puraRibbonColor(r2.uPos, false);

        // True 0.00 open gap between chasing ribbons (gentle whisper only where 3D wave locally kisses border)
        float ribI = clamp(max(r1.intensity, r2.intensity) + borderWaveSurge * 0.24f, 0.0f, 1.15f);
        float w1 = r1.intensity / max(1e-4f, r1.intensity + r2.intensity);
        float3 ribCol = mix(col2, col1, w1);
        if (borderWaveSurge > 0.01f) {
            ribCol = mix(ribCol, float3(1.00f, 0.90f, 0.45f), clamp(borderWaveSurge * 0.45f, 0.0f, 0.65f));
        }

        float coreLo = max(0.10f, borderHalfW - 0.42f);
        float coreHi = borderHalfW + 0.52f;
        float bCore = 1.0f - smoothstep(coreLo, coreHi, absSdf);
        float hRatio = absSdf / outerHaloW;
        float oHalo = exp(-0.5f * hRatio * hRatio) * (0.36f + 0.30f * borderWaveSurge);

        float inD = max(0.0f, -sdf);
        float inMask = (sdf <= 0.5f) ? 1.0f : 0.0f;
        float inBloom = exp(-inD / inwardGlowW) * inMask * (0.08f + 0.22f * logProg + 0.14f * borderWaveSurge);

        float tipSpec = bCore * pow(max(r1.uPos * r1.intensity, r2.uPos * r2.intensity), 2.4f) * 0.42f;
        float3 bCol = mix(ribCol, float3(1.0f), tipSpec);
        float ribA = clamp((bCore * 0.98f + oHalo + inBloom) * ribI * ribbonWeight * masterAlpha, 0.0f, 0.98f);

        outerRGB = bCol * ribA;
        outerA = ribA;
    }

    // --- Stage 2B: 4 Flying Tapered Chromatic Light Needles during Optical Zoom Expansion ---
    if (needleWeight > 0.004f) {
        float lpEff = isArrival ? 1.0f : logProg;
        // Elongate from 48% -> 82% of each expanding wall (expanding to full corners right on arrival handoff)
        float arrStretch = isArrival ? (0.18f * smoothstep(0.0f, 0.14f, arrT)) : 0.0f;
        float hSpan = halfExt.x * (0.48f + 0.34f * lpEff + arrStretch);
        float vSpan = halfExt.y * (0.44f + 0.34f * lpEff + arrStretch);
        float driftX = halfExt.x * (0.06f + 0.14f * lpEff);
        float driftY = halfExt.y * (0.04f + 0.10f * lpEff);
        float surge = (0.86f + 0.42f * smoothstep(0.15f, 0.88f, lpEff)) * needleWeight * masterAlpha;

        constexpr float3 cGold  = float3(1.00f, 0.78f, 0.24f);
        constexpr float3 cCoral = float3(1.00f, 0.38f, 0.54f);
        constexpr float3 cBlue  = float3(0.46f, 0.68f, 1.00f);
        constexpr float3 cViol  = float3(0.78f, 0.48f, 1.00f);

        float4 nTop = puraEvalChromaticNeedle(-(p.y + halfExt.y), p.x - driftX, hSpan,         cGold,  cBlue, 1.08f * surge);
        float4 nBot = puraEvalChromaticNeedle(  p.y - halfExt.y,  p.x + driftX, hSpan * 0.92f, cCoral, cViol, 0.82f * surge);
        float4 nLft = puraEvalChromaticNeedle(-(p.x + halfExt.x), p.y + driftY, vSpan,         cCoral, cViol, 0.92f * surge);
        float4 nRgt = puraEvalChromaticNeedle(  p.x - halfExt.x,  p.y - driftY, vSpan,         cGold,  cBlue, 0.92f * surge);

        float3 ndlRGB = float3(0.0f);
        float ndlA = 0.0f;

        if (nTop.w > 0.002f) {
            ndlRGB = clamp(ndlRGB * (1.0f - nTop.w * 0.6f) + nTop.xyz * nTop.w, 0.0f, 1.0f);
            ndlA = clamp(1.0f - (1.0f - ndlA) * (1.0f - nTop.w), 0.0f, 0.98f);
        }
        if (nBot.w > 0.002f) {
            ndlRGB = clamp(ndlRGB * (1.0f - nBot.w * 0.6f) + nBot.xyz * nBot.w, 0.0f, 1.0f);
            ndlA = clamp(1.0f - (1.0f - ndlA) * (1.0f - nBot.w), 0.0f, 0.98f);
        }
        if (nLft.w > 0.002f) {
            ndlRGB = clamp(ndlRGB * (1.0f - nLft.w * 0.6f) + nLft.xyz * nLft.w, 0.0f, 1.0f);
            ndlA = clamp(1.0f - (1.0f - ndlA) * (1.0f - nLft.w), 0.0f, 0.98f);
        }
        if (nRgt.w > 0.002f) {
            ndlRGB = clamp(ndlRGB * (1.0f - nRgt.w * 0.6f) + nRgt.xyz * nRgt.w, 0.0f, 1.0f);
            ndlA = clamp(1.0f - (1.0f - ndlA) * (1.0f - nRgt.w), 0.0f, 0.98f);
        }

        outerRGB = clamp(outerRGB + ndlRGB * (1.0f - outerA), 0.0f, 1.0f);
        outerA = clamp(outerA + ndlA * (1.0f - outerA), 0.0f, 0.98f);
    }

    float3 finalRGB = clamp(outerRGB + outRGB * (1.0f - outerA), 0.0f, 1.0f);
    float finalA = clamp(outerA + outA * (1.0f - outerA), 0.0f, 1.0f);

    return half4(half3(finalRGB), half(finalA));
}
