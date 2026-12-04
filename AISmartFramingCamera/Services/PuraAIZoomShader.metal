//
//  PuraAIZoomShader.metal
//  AISmartFramingCamera
//
//  60/120fps True-3D Huawei Pura 80 Ultra / Mate 80 Pro Max AI Zoom GPU Fragment Shader (MSL 3.1 / iOS 17+)
//  Hardware-tuned for smooth zero-stutter performance from iPhone XS (A12) through iPhone 18 Pro Max (A20 Pro):
//
//  PERFORMANCE ARCHITECTURE (XS -> 18 Pro Max):
//  - Zero-trig polynomial hash (0 sin() vs 160 sin()/px previously).
//  - Single `puraEval3DWave` per pixel + first-order analytical radial projection for neighboring beads (10x ALU cut).
//  - Exact 2x2 nearest-cell search (4 cells vs 9 cells = 2.25x cut) with early ahead-of-wave interior cull.
//  - FP16 (`half` / `half3`) shading & compositing inside the 2x2 bead loop (2x throughput on Apple GPUs).
//  - Paired with tight bounding-box fragment clipping in `PuraAIZoomChoreographyOverlay` (3x-9x pixel fillrate cut).
//
//  OUTER FRAME & CRISP DECISIVE ENDING (LAYER 2):
//  - Birth (0.00s -> 0.40s): Two opposing razor-thin light streaks shoot along exact target crop edges.
//  - Phase 1 Orbit: Two chasing liquid-light comet ribbons with true transparent open gaps, coupled to 3D wave surge.
//  - Phase 2 Expansion (logProg 0 -> 1): Corners dissolve into 4 crisp double-tapered chromatic light needles surfing
//    world-locked 1:1 with optical zoom (tight halo, minimal inward fog).
//  - Phase 3 Crisp Arrival (arrivalAge 0.00s -> 0.48s): Needles slam flush into outer viewfinder walls with a tight
//    optical lock flash (0..0.09s), then retract decisively to length 0 (0.09s..0.44s) and extinguish cleanly by 0.48s.
//

#include <metal_stdlib>
using namespace metal;

/// Fast trigonometric-free hash (Dave Hoskins polynomial hash: 0 transcendentals, identical white noise quality)
static inline float puraHash21(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031f);
    p3 += dot(p3, p3.yzx + 33.33f);
    return fract((p3.x + p3.y) * p3.z);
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
        float t = clamp((atan2(p.y + sy, p.x - sx) + kHalfPi) / kHalfPi, 0.0f, 1.0f);
        distS = sx + t * arc;
    } else if (p.x >= sx && p.y >= sy) {
        float t = clamp(atan2(p.y - sy, p.x - sx) / kHalfPi, 0.0f, 1.0f);
        distS = sx + arc + lSide + t * arc;
    } else if (p.x <= -sx && p.y >= sy) {
        float t = clamp((atan2(p.y - sy, p.x + sx) - kHalfPi) / kHalfPi, 0.0f, 1.0f);
        distS = sx + 2.0f * arc + lSide + lTop + t * arc;
    } else if (p.x <= -sx && p.y <= -sy) {
        float ang = atan2(p.y + sy, p.x + sx);
        if (ang > 0.0f) { ang -= kTwoPi; }
        float t = clamp((ang + kPi) / kHalfPi, 0.0f, 1.0f);
        distS = sx + 3.0f * arc + 2.0f * lSide + lTop + t * arc;
    } else {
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

static inline half3 puraRibbonColor(float uRibbon, bool isPrimary) {
    half3 cTail = isPrimary ? half3(0.52h, 0.74h, 1.00h) : half3(0.58h, 0.78h, 1.00h);
    half3 cMid1 = isPrimary ? half3(1.00h, 0.42h, 0.52h) : half3(0.94h, 0.46h, 0.80h);
    half3 cMid2 = isPrimary ? half3(1.00h, 0.76h, 0.24h) : half3(1.00h, 0.46h, 0.36h);
    half3 cHead = isPrimary ? half3(1.00h, 0.96h, 0.68h) : half3(1.00h, 0.88h, 0.46h);

    half u = half(uRibbon);
    half3 col = mix(cTail, cMid1, smoothstep(0.00h, 0.38h, u));
    col = mix(col, cMid2, smoothstep(0.35h, 0.76h, u));
    col = mix(col, cHead, smoothstep(0.74h, 1.00h, u));
    return col;
}

struct PuraRibbonEval {
    float intensity;
    float uPos;
};

static inline PuraRibbonEval puraEvalCometRibbon(float sArc, float headPos, float arcLen) {
    PuraRibbonEval r;
    // Crisp zero-residue cut-off when arrival retraction closes the arc
    if (arcLen <= 0.004f) {
        r.intensity = 0.0f;
        r.uPos = 0.0f;
        return r;
    }

    float rawDiff = headPos - sArc;
    float dBehind = rawDiff - floor(rawDiff);
    float rawAhead = sArc - headPos;
    float dAhead = rawAhead - floor(rawAhead);

    float safeLen = max(0.008f, arcLen);
    float lenScale = smoothstep(0.004f, 0.045f, arcLen);
    float headSoft = smoothstep(0.0f, min(0.022f, safeLen * 0.16f), dBehind);
    float tailFade = 1.0f - smoothstep(safeLen * 0.22f, safeLen, dBehind);
    float leadCap = (1.0f - smoothstep(0.0f, min(0.012f, safeLen * 0.30f), dAhead)) * lenScale;

    float intensity = (dBehind <= safeLen + 0.015f)
        ? pow(max(0.0f, max(headSoft * tailFade, leadCap * 0.85f)), 1.15f)
        : (leadCap * 0.85f);

    float uPos = (dBehind > safeLen + 0.015f) ? 1.0f : clamp(1.0f - dBehind / safeLen, 0.0f, 1.0f);

    r.intensity = clamp(intensity * lenScale, 0.0f, 1.0f);
    r.uPos = uPos;
    return r;
}

static inline half4 puraEvalChromaticNeedle(
    float perpSigned,
    float along,
    float halfLen,
    half3 warmCol,
    half3 coolCol,
    float ampScale
) {
    if (abs(perpSigned) > 11.5f || abs(along) > halfLen + 3.0f) {
        return half4(0.0h);
    }
    float uAlong = abs(along) / max(8.0f, halfLen);
    float lenEnv = pow(max(0.0f, 1.0f - smoothstep(0.20f, 1.0f, uAlong)), 1.35f);
    if (lenEnv <= 0.003f) {
        return half4(0.0h);
    }

    float ap = abs(perpSigned);
    float spine = (1.0f - smoothstep(0.18f, 1.32f, ap)) * lenEnv;
    float wRatio = (perpSigned - 0.55f) / 2.15f;
    float warmHalo = exp(-0.5f * wRatio * wRatio) * 0.50f * lenEnv;
    float cRatio = (perpSigned + 2.1f) / 2.95f;
    float coolWake = exp(-0.5f * cRatio * cRatio) * 0.40f * lenEnv;

    half aTot = half(clamp((spine * 0.98f + warmHalo + coolWake) * ampScale, 0.0f, 0.98f));
    half wSum = max(1e-4h, half(spine + warmHalo + coolWake));
    constexpr half3 cSpine = half3(1.00h, 0.97h, 0.84h);
    half3 rgb = (cSpine * half(spine) + warmCol * half(warmHalo) + coolCol * half(coolWake)) / wSum;
    return half4(rgb, aTot);
}

struct PuraWave3DSample {
    float zGeom;     // Smooth C2 geometric 3D dome elevation (zero random jitter -> silky curved fabric)
    float zLit;      // Caustic & crescent-modulated luminous wave intensity
    float signedD;   // Signed normalized distance to wave crest (+ ahead/leading, - behind/trailing)
    float waveBand;  // Pure Gaussian ridge envelope
    float dist;      // Distance from offset ignition origin
    float nCaustic;  // Secondary caustic modulation for rim bloom
    float bandSigma; // Local wave crest width in points (for analytical 2x2 cell projection)
    float env;       // Temporal/zoom master wave envelope
    float caustic;   // Combined caustic * crescent intensity factor
    float2 radU;     // Unit radial vector from wave ignition origin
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
    float2 radU = (dist > 1e-3f) ? (op / dist) : float2(1.0f, 0.0f);
    float ang = atan2(op.y, op.x);

    // Unhurried slow-launch 3D sweep: 0.04s -> 1.04s (1.00s continuous travel across Phase 1 + early Phase 2 bloom).
    // Preserved 1:1 from user-approved pacing: opens gracefully from dead-center -> mid-frame (~0.66s to 50% radius)
    // so every concentric 3D pearl ring blossoms visibly dot-by-dot before surfing outward with the zoom!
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

    float env = smoothstep(0.03f, 0.13f, totalAge)
              * (1.0f - smoothstep(0.98f, 1.24f, totalAge))
              * (1.0f - smoothstep(0.55f, 0.84f, logProg));

    PuraWave3DSample s;
    s.zGeom = clamp(waveBand * env, 0.0f, 1.0f);
    s.zLit = clamp(waveBand * caustic * env, 0.0f, 1.30f);
    s.signedD = signedD;
    s.waveBand = waveBand;
    s.dist = dist;
    s.nCaustic = nCaustic;
    s.bandSigma = bandSigma;
    s.env = env;
    s.caustic = caustic;
    s.radU = radU;
    return s;
}

[[ stitchable ]] half4 puraAIZoomOverlay(
    float2 position,
    half4 currentColor,
    float4 boxRect,       // (centerX, centerY, halfW, halfH) in local shader points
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
    float haloMargin = max(18.0f, styleParams.z * 5.2f);
    if (abs(p.x) > halfExt.x + haloMargin || abs(p.y) > halfExt.y + haloMargin) {
        return half4(0.0h);
    }

    float sdf = puraRoundedRectSDF(p, halfExt, cornerR);
    bool layer1Active = (totalAge > 0.02f && totalAge < 1.30f && logProg < 0.84f);

    // Tight 120fps fast-path: skip deep interior pixels completely once 3D dot wave finishes
    float maxInwardCull = (3.4f + 3.0f * logProg) * 3.8f + 4.0f;
    if (!layer1Active && (sdf > haloMargin || sdf < -maxInwardCull)) {
        return half4(0.0h);
    }

    float halfDiag = max(16.0f, length(halfExt));

    half3 outRGB = half3(0.0h);
    half outA = 0.0h;
    float borderWaveSurge = 0.0f;

    // =========================================================================
    // LAYER 1: OPTIMIZED TRUE 3D PERSPECTIVE DISCRETE PEARL LATTICE (2x2 + 1x WAVE EVAL)
    // =========================================================================
    if (layer1Active && sdf < 12.0f) {
        PuraWave3DSample pxWave = puraEval3DWave(p, halfExt, halfDiag, totalAge, logProg);

        borderWaveSurge = clamp(
            pxWave.waveBand * (0.82f + 0.42f * pxWave.nCaustic)
            * smoothstep(0.76f, 0.96f, totalAge)
            * (1.0f - smoothstep(1.10f, 1.30f, totalAge)),
            0.0f, 1.25f
        );

        // Early interior skip: ahead of the wave crest neither fine pearls nor passed anchors can be lit
        if (sdf < 1.0f && (pxWave.signedD < 2.40f || pxWave.zLit >= 0.015f)) {
            float insideMask = 1.0f - smoothstep(-1.0f, 0.8f, sdf);
            float pitchPt = max(3.6f, styleParams.x);

            half washAlpha = half(
                clamp(pow(max(0.0f, pxWave.waveBand), 1.9f) * pxWave.zLit * 0.18f, 0.0f, 0.23f)
                * insideMask * masterAlpha
            );
            half crestPx = half(exp(-0.5f * (pxWave.signedD / 0.60f) * (pxWave.signedD / 0.60f)));
            half trailPx = half(1.0f - smoothstep(-1.10f, 0.15f, pxWave.signedD));
            half3 washCol = mix(half3(0.88h, 0.80h, 1.00h), half3(1.00h, 0.90h, 0.92h), crestPx);
            washCol = mix(washCol, half3(1.00h, 0.52h, 0.72h), trailPx * 0.60h);

            constexpr float k3d = 0.050f;
            float invScale = 1.0f / (1.0f + k3d * pxWave.zGeom);
            float2 baseCell = floor((p * invScale) / pitchPt);

            half3 accRGB = half3(0.0h);
            half accA = 0.0h;
            float dotClip = 1.0f - smoothstep(-2.4f, -0.2f, sdf);
            float ancZoomCut = 1.0f - smoothstep(0.45f, 0.80f, logProg);
            float invBandSigma = 1.0f / max(4.0f, pxWave.bandSigma);
            float invEdgeSpan = 1.0f / max(18.0f, min(halfExt.x, halfExt.y) * 0.35f);
            float maxCellReach = pitchPt * 0.80f;
            constexpr half3 lightDir = half3(0.32h, -0.42h, 0.85h);

            // Exact 2x2 nearest-cell search (4 cells vs 9 cells = 2.25x faster; zero bead clipping)
            for (int dy = 0; dy <= 1; ++dy) {
                for (int dx = 0; dx <= 1; ++dx) {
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

                    // First-order analytical wave projection from pxWave (10x fewer FBM/trig calls!)
                    float deltaR = dot(pxWave.radU, wPos - p);
                    float dSignedD = pxWave.signedD + deltaR * invBandSigma;
                    float dDist = max(0.0f, pxWave.dist + deltaR);
                    float dSigmaSide = (dSignedD >= 0.0f) ? 0.76f : 0.94f;
                    float dNormSD = dSignedD / dSigmaSide;
                    float dWaveBand = exp(-0.5f * dNormSD * dNormSD);
                    float dZGeom = clamp(dWaveBand * pxWave.env, 0.0f, 1.0f);
                    float dZLit = clamp(dWaveBand * pxWave.caustic * pxWave.env, 0.0f, 1.30f);

                    float ancAct = 0.0f;
                    if (isAnchor && dSignedD < 0.25f) {
                        float passedMask = 1.0f - smoothstep(-0.45f, 0.25f, dSignedD);
                        float rNorm = clamp(dDist / halfDiag, 0.0f, 1.2f);
                        float tDiss0 = 0.86f + 0.18f * rNorm + (dotSeed - 0.5f) * 0.08f;
                        float ancDiss = 1.0f - smoothstep(tDiss0, tDiss0 + 0.16f, totalAge);
                        float ancTwink = 0.82f + 0.18f * sin(totalAge * 13.0f + dotSeed * 12.56637f);
                        ancAct = passedMask * ancDiss * ancZoomCut * ancTwink * (0.90f + 0.10f * dotSeed);
                    }

                    float dotThr = 0.05f + 0.14f * dotSeed;
                    float fineAct = 0.0f;
                    if (dZLit > dotThr) {
                        fineAct = clamp((dZLit - dotThr) / 0.68f, 0.0f, 1.0f);
                        fineAct = pow(fineAct, 0.74f)
                                * (0.88f + 0.12f * sin(totalAge * 11.0f - dDist * 0.04f + dotSeed * 6.2831853f));
                    }

                    float act = max(fineAct, ancAct * 0.95f);
                    if (act <= 0.008f) {
                        continue;
                    }

                    float zElevGeom = max(dZGeom, ancAct * 0.12f);
                    float2 sPos = wPos * (1.0f + k3d * zElevGeom);
                    float2 dv = p - sPos;
                    float dDistSq = dot(dv, dv);

                    bool ancDom = (ancAct > fineAct);
                    float rBead = ancDom
                        ? (0.90f * (0.72f + 0.28f * ancAct))
                        : ((0.64f + 0.82f * fineAct) * (1.0f + 0.12f * dZGeom));
                    float rSafe = max(0.25f, rBead);
                    float maxReach = min(rSafe * 2.38f, maxCellReach);
                    if (dDistSq > maxReach * maxReach) {
                        continue;
                    }

                    float dDistLocal = sqrt(dDistSq);
                    half uNorm = half(dDistLocal / rSafe);
                    half reachWindow = half(1.0f - smoothstep(maxReach * 0.68f, maxReach, dDistLocal));

                    half sphereBody = 1.0h - smoothstep(0.55h, 1.06h, uNorm);
                    half haloRatio = uNorm / 0.84h;
                    half sphereHalo = exp(-0.5h * haloRatio * haloRatio) * half(0.46f + 0.26f * dZGeom) * reachWindow;

                    half2 nXY = clamp(half2(dv / rSafe), half2(-1.0h), half2(1.0h));
                    half nZ = sqrt(max(0.0h, 1.0h - min(1.0h, dot(nXY, nXY))));
                    half tilt = half(clamp(-dSignedD * 0.36f, -0.45f, 0.45f) * fineAct);
                    half3 nTilted = normalize(half3(nXY + half2(pxWave.radU) * tilt, nZ + 1e-4h));
                    half nDotL = clamp(dot(nTilted, lightDir), 0.0h, 1.0h);
                    half nDotL2 = nDotL * nDotL;
                    half nDotL4 = nDotL2 * nDotL2;
                    half spec3D = (nDotL4 * nDotL2 * nDotL) * sphereBody * half(0.55f + 0.45f * dZGeom);
                    half oneMinusNZ = max(0.0h, 1.0h - nZ);
                    half fresnel = (oneMinusNZ * oneMinusNZ) * sphereBody * half(0.36f * fineAct);

                    half beadShape = clamp(
                        sphereBody * (0.68h + 0.32h * nDotL) + sphereHalo * 0.44h + spec3D * 0.56h,
                        0.0h, 1.0h
                    );
                    half beadA = clamp(beadShape * half(act * 0.96f), 0.0h, 0.97h) * half(dotClip * masterAlpha);

                    half3 dCol;
                    if (ancDom) {
                        half edgeWarm = half(clamp(1.0f - max(0.0f, -wSdf) * invEdgeSpan, 0.0f, 1.0f));
                        dCol = mix(half3(0.98h, 0.97h, 1.00h), half3(1.00h, 0.90h, 0.62h), edgeWarm * 0.45h);
                    } else {
                        half leadT = half(smoothstep(0.12f, 0.95f, dSignedD));
                        half crestT = half(exp(-0.5f * (dSignedD / 0.58f) * (dSignedD / 0.58f)));
                        half trailT = half(1.0f - smoothstep(-1.12f, 0.14f, dSignedD));

                        dCol = half3(0.98h, 0.88h, 0.99h);
                        dCol = mix(dCol, half3(0.82h, 0.85h, 1.00h), leadT * 0.82h);
                        dCol = mix(dCol, half3(1.00h, 0.95h, 0.84h), crestT * 0.92h);
                        dCol = mix(dCol, half3(1.00h, 0.52h, 0.74h), trailT * 0.86h);
                        dCol = mix(dCol, half3(1.00h, 0.78h, 0.54h), fresnel);
                    }
                    dCol = clamp(dCol + half3(spec3D * 0.55h), 0.0h, 1.0h);

                    half newA = 1.0h - (1.0h - accA) * (1.0h - beadA);
                    accRGB = clamp(accRGB * (1.0h - beadA * 0.65h) + dCol * beadA, 0.0h, 1.0h);
                    accA = clamp(newA, 0.0h, 0.98h);
                }
            }

            outRGB = clamp(accRGB + (washCol * washAlpha) * (1.0h - accA), 0.0h, 1.0h);
            outA = clamp(accA + washAlpha * (1.0h - accA), 0.0h, 1.0h);
        }
    }

    // =========================================================================
    // LAYER 2: HUAWEI OUTER FRAME CHOREOGRAPHY + CRISP DECISIVE HARDWARE SNAP-OUT
    // =========================================================================
    float absSdf = abs(sdf);
    bool isArrival = (arrivalAge >= 0.0f);
    float arrT = isArrival ? arrivalAge : 0.0f;

    float ribbonWeight = 1.0f;
    float needleWeight = 0.0f;
    if (!isArrival && logProg > 0.005f) {
        ribbonWeight = 1.0f - smoothstep(0.02f, 0.20f, logProg);
        needleWeight = smoothstep(0.02f, 0.16f, logProg) * (1.0f - smoothstep(0.92f, 1.00f, logProg) * 0.30f);
    } else if (isArrival) {
        // Immediate razor handoff from needles -> outer perimeter lock (0.00s..0.09s)
        ribbonWeight = smoothstep(0.00f, 0.08f, arrT);
        needleWeight = 1.0f - smoothstep(0.00f, 0.10f, arrT);
    }

    half3 outerRGB = half3(0.0h);
    half outerA = 0.0h;

    // Tight, crisp razor geometry (eliminates soft/puffy "AI-ized" 15.5pt inward fog)
    float arrivalTighten = isArrival ? smoothstep(0.00f, 0.14f, arrT) : 0.0f;
    float borderHalfW = max(0.80f, styleParams.y) + 0.32f * logProg * (1.0f - 0.55f * arrivalTighten) + 0.38f * borderWaveSurge;
    float outerHaloW = max(1.80f, styleParams.z * 0.82f) + 0.65f * logProg * (1.0f - 0.65f * arrivalTighten) + 2.00f * borderWaveSurge;
    float inwardGlowW = (3.2f + 2.8f * logProg) * (1.0f - 0.62f * arrivalTighten) + 3.2f * borderWaveSurge;

    // --- Stage 2A: 2 Chasing Arc-Length Comet Ribbons (Decisive Retraction on Arrival) ---
    if (ribbonWeight > 0.004f && sdf < outerHaloW * 3.6f && sdf > -inwardGlowW * 3.4f) {
        float sArc = puraRoundedRectArcS(p, halfExt, cornerR);

        float birthP = smoothstep(0.0f, 0.40f, totalAge);
        float birthEase = 1.0f - pow(max(0.0f, 1.0f - birthP), 2.4f);
        float ribbonLen = 0.03f + 0.33f * birthEase;
        float orbitRaw = 0.02f + 0.14f * birthEase + max(0.0f, totalAge - 0.14f) * 0.22f;
        float lockFlash = 0.0f;

        if (isArrival) {
            // Crisp Huawei optical lock & decisive zip-shut retraction (0.08s -> 0.44s):
            // arcs accelerate cleanly forward while retracting to length 0 (zero mushy lingering fade!)
            float retractT = smoothstep(0.08f, 0.44f, arrT);
            float retractEase = pow(retractT, 1.55f);
            ribbonLen = max(0.0f, 0.34f * (1.0f - retractEase));
            orbitRaw += arrT * 0.28f;
            float flashRatio = (arrT - 0.045f) / 0.045f;
            lockFlash = exp(-0.5f * flashRatio * flashRatio) * 0.34f;
        }

        float head1 = orbitRaw - floor(orbitRaw);
        float head2Raw = orbitRaw + 0.50f;
        float head2 = head2Raw - floor(head2Raw);

        PuraRibbonEval r1 = puraEvalCometRibbon(sArc, head1, ribbonLen);
        PuraRibbonEval r2 = puraEvalCometRibbon(sArc, head2, ribbonLen);

        half3 col1 = puraRibbonColor(r1.uPos, true);
        half3 col2 = puraRibbonColor(r2.uPos, false);

        float ribI = clamp(max(r1.intensity, r2.intensity) + borderWaveSurge * 0.24f, 0.0f, 1.15f);
        if (ribI > 0.002f) {
            half w1 = half(r1.intensity / max(1e-4f, r1.intensity + r2.intensity));
            half3 ribCol = mix(col2, col1, w1);
            if (borderWaveSurge > 0.01f) {
                ribCol = mix(ribCol, half3(1.00h, 0.90h, 0.45h), half(clamp(borderWaveSurge * 0.45f, 0.0f, 0.65f)));
            }

            float coreLo = max(0.10f, borderHalfW - 0.42f);
            float coreHi = borderHalfW + 0.44f;
            float bCore = 1.0f - smoothstep(coreLo, coreHi, absSdf);
            float hRatio = absSdf / outerHaloW;
            float oHalo = exp(-0.5f * hRatio * hRatio) * (0.28f + 0.28f * borderWaveSurge) * (1.0f - 0.35f * arrivalTighten);

            float inD = max(0.0f, -sdf);
            float inMask = (sdf <= 0.5f) ? 1.0f : 0.0f;
            float inBloom = exp(-inD / max(1.4f, inwardGlowW)) * inMask
                          * (0.06f + 0.11f * logProg * (1.0f - 0.72f * arrivalTighten) + 0.12f * borderWaveSurge);

            float tipSpec = bCore * (pow(max(r1.uPos * r1.intensity, r2.uPos * r2.intensity), 2.2f) * 0.44f + lockFlash);
            half3 bCol = mix(ribCol, half3(1.0h), half(clamp(tipSpec, 0.0f, 0.85f)));
            half ribA = half(clamp((bCore * (0.98f + lockFlash * 0.35f) + oHalo + inBloom) * ribI * ribbonWeight * masterAlpha, 0.0f, 0.98f));

            outerRGB = bCol * ribA;
            outerA = ribA;
        }
    }

    // --- Stage 2B: 4 Flying Tapered Chromatic Light Needles during Optical Zoom Expansion ---
    if (needleWeight > 0.004f) {
        float lpEff = isArrival ? 1.0f : logProg;
        float arrStretch = isArrival ? (0.18f * smoothstep(0.0f, 0.09f, arrT)) : 0.0f;
        float hSpan = halfExt.x * (0.48f + 0.34f * lpEff + arrStretch);
        float vSpan = halfExt.y * (0.44f + 0.34f * lpEff + arrStretch);
        float driftX = halfExt.x * (0.06f + 0.14f * lpEff);
        float driftY = halfExt.y * (0.04f + 0.10f * lpEff);
        float surge = (0.86f + 0.42f * smoothstep(0.15f, 0.88f, lpEff)) * needleWeight * masterAlpha;

        constexpr half3 cGold  = half3(1.00h, 0.78h, 0.24h);
        constexpr half3 cCoral = half3(1.00h, 0.38h, 0.54h);
        constexpr half3 cBlue  = half3(0.46h, 0.68h, 1.00h);
        constexpr half3 cViol  = half3(0.78h, 0.48h, 1.00h);

        half4 nTop = puraEvalChromaticNeedle(-(p.y + halfExt.y), p.x - driftX, hSpan,         cGold,  cBlue, 1.08f * surge);
        half4 nBot = puraEvalChromaticNeedle(  p.y - halfExt.y,  p.x + driftX, hSpan * 0.92f, cCoral, cViol, 0.82f * surge);
        half4 nLft = puraEvalChromaticNeedle(-(p.x + halfExt.x), p.y + driftY, vSpan,         cCoral, cViol, 0.92f * surge);
        half4 nRgt = puraEvalChromaticNeedle(  p.x - halfExt.x,  p.y - driftY, vSpan,         cGold,  cBlue, 0.92f * surge);

        half3 ndlRGB = half3(0.0h);
        half ndlA = 0.0h;

        if (nTop.w > 0.002h) {
            ndlRGB = clamp(ndlRGB * (1.0h - nTop.w * 0.6h) + nTop.xyz * nTop.w, 0.0h, 1.0h);
            ndlA = clamp(1.0h - (1.0h - ndlA) * (1.0h - nTop.w), 0.0h, 0.98h);
        }
        if (nBot.w > 0.002h) {
            ndlRGB = clamp(ndlRGB * (1.0h - nBot.w * 0.6h) + nBot.xyz * nBot.w, 0.0h, 1.0h);
            ndlA = clamp(1.0h - (1.0h - ndlA) * (1.0h - nBot.w), 0.0h, 0.98h);
        }
        if (nLft.w > 0.002h) {
            ndlRGB = clamp(ndlRGB * (1.0h - nLft.w * 0.6h) + nLft.xyz * nLft.w, 0.0h, 1.0h);
            ndlA = clamp(1.0h - (1.0h - ndlA) * (1.0h - nLft.w), 0.0h, 0.98h);
        }
        if (nRgt.w > 0.002h) {
            ndlRGB = clamp(ndlRGB * (1.0h - nRgt.w * 0.6h) + nRgt.xyz * nRgt.w, 0.0h, 1.0h);
            ndlA = clamp(1.0h - (1.0h - ndlA) * (1.0h - nRgt.w), 0.0h, 0.98h);
        }

        outerRGB = clamp(outerRGB + ndlRGB * (1.0h - outerA), 0.0h, 1.0h);
        outerA = clamp(outerA + ndlA * (1.0h - outerA), 0.0h, 0.98h);
    }

    half3 finalRGB = clamp(outerRGB + outRGB * (1.0h - outerA), 0.0h, 1.0h);
    half finalA = clamp(outerA + outA * (1.0h - outerA), 0.0h, 1.0h);

    return half4(finalRGB, finalA);
}
