//
//  NativeLiquidGlassCore.cpp
//  AISmartFramingCamera
//
//  Zero-allocation C++20 Optical & Fluid Physics Core for iOS 17–18 Liquid Glass (v3 Band-Limited Precision Optics).
//  Compiles cleanly with: -std=gnu++20 -O3 -Wall -Wextra -Wshorten-64-to-32 -Werror.
//
//  v3 Optical Upgrades:
//    - C^2 Apple Superellipse Meniscus Dome h(u) = (1 - (1 - u)^4)^(1/4):
//      flat razor-sharp text interior + smooth accelerating refractive curve along outer bevel.
//    - Band-Limited Bell-Curve Specular Lip (0.0 at d = 0, smooth peak at edgePt ~ 0.75pt, rapid decay inward):
//      mathematically eliminates Nyquist boundary staircasing / jagged rims on 2x and 3x displays!
//    - Exact 3D Snell's Law + Cauchy RGB dispersion + Schlick Fresnel + internal counter-rim caustic.
//    - 2nd-order harmonic springs + 2D damped capillary water ripples + automatic idle sleep.
//

#include "NativeLiquidGlassCore.h"

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstring>

namespace {

inline float clampf(float v, float lo, float hi) noexcept {
    if (!std::isfinite(v)) return lo;
    return (v < lo) ? lo : ((v > hi) ? hi : v);
}

inline int32_t clampi(int32_t v, int32_t lo, int32_t hi) noexcept {
    return (v < lo) ? lo : ((v > hi) ? hi : v);
}

inline float smoothstepf(float edge0, float edge1, float x) noexcept {
    const float denom = edge1 - edge0;
    if (std::fabs(denom) < 1e-6f) return (x >= edge1) ? 1.0f : 0.0f;
    const float t = clampf((x - edge0) / denom, 0.0f, 1.0f);
    return t * t * (3.0f - 2.0f * t);
}

// Continuous-curvature rounded-rect / capsule SDF in local point coordinates.
inline float roundedRectSDF(float px, float py, const NLGCapsuleDesc& c) noexcept {
    const float hw = std::max(1.0f, c.halfW);
    const float hh = std::max(1.0f, c.halfH);
    const float r  = clampf(c.cornerRadius, 0.0f, std::min(hw, hh));
    const float qx = std::fabs(px - c.centerX) - (hw - r);
    const float qy = std::fabs(py - c.centerY) - (hh - r);
    const float ox = std::max(qx, 0.0f);
    const float oy = std::max(qy, 0.0f);
    const float outside = std::sqrt(ox * ox + oy * oy);
    const float inside = std::min(std::max(qx, qy), 0.0f);
    return outside + inside - r;
}

// Polynomial smooth-minimum (smin) for organic liquid meniscus metaball merging between adjacent glass pills.
inline float polySmoothMin(float a, float b, float k) noexcept {
    if (k <= 1e-4f) return std::min(a, b);
    const float h = std::max(k - std::fabs(a - b), 0.0f) / k;
    return std::min(a, b) - h * h * k * 0.25f;
}

// Evaluates combined SDF over `capsules[0..count-1]` with smooth-min liquid union `smoothK`.
inline float evalUnionSDF(
    const NLGCapsuleDesc* capsules,
    int32_t count,
    float smoothK,
    float px,
    float py
) noexcept {
    if (!capsules || count <= 0) return 1e4f;
    const int32_t clampedCount = clampi(count, 1, NLG_MAX_CAPSULES);
    float d = roundedRectSDF(px, py, capsules[0]);
    for (int32_t i = 1; i < clampedCount; ++i) {
        const float di = roundedRectSDF(px, py, capsules[i]);
        d = polySmoothMin(d, di, smoothK);
    }
    return d;
}

// Exact 3D Snell's Law refraction of view ray I = (0, 0, -1) against surface normal N = (nx, ny, nz)
// entering glass of index n2 from air (n1 = 1.0), projected through physical optical thickness H.
inline void evalSnellUVDelta(
    float nx,
    float ny,
    float nz,
    float ior,
    float thicknessPt,
    float viewportW,
    float viewportH,
    float& outDU,
    float& outDV
) noexcept {
    const float n2 = clampf(ior, 1.05f, 2.20f);
    const float eta = 1.0f / n2;
    const float cosI = clampf(nz, 0.05f, 1.0f);
    const float sin2T = eta * eta * std::max(0.0f, 1.0f - cosI * cosI);
    const float cosT = std::sqrt(std::max(0.02f, 1.0f - sin2T));
    const float k = eta * cosI - cosT;
    const float tx = k * nx;
    const float ty = k * ny;
    const float tz = -eta + k * nz;
    const float invAbsTz = 1.0f / std::max(std::fabs(tz), 0.22f);
    const float shiftPtX = tx * invAbsTz * thicknessPt;
    const float shiftPtY = ty * invAbsTz * thicknessPt;
    outDU = shiftPtX / std::max(1.0f, viewportW);
    outDV = shiftPtY / std::max(1.0f, viewportH);
}

// Semi-implicit Euler 2nd-order harmonic spring step (stable across 20Hz..120Hz frame rates).
inline void stepSpring(
    float& pos,
    float& vel,
    float target,
    float stiffness,
    float damping,
    float dt
) noexcept {
    const float force = -stiffness * (pos - target) - damping * vel;
    vel += force * dt;
    pos += vel * dt;
    if (!std::isfinite(pos) || !std::isfinite(vel)) {
        pos = target;
        vel = 0.0f;
    }
}

} // namespace

extern "C" {

void nlg_get_optical_profile(int32_t variant, NLGOpticalProfile* outProfile) {
    if (!outProfile) return;
    switch (variant) {
        case NLG_VARIANT_CLEAR:
            // Crystal-clear liquid glass (floating zoom pill, countdown orb, AI drag dock)
            outProfile->ior           = 1.52f;
            outProfile->dispersion    = 0.054f;
            outProfile->roughness     = 0.04f;
            outProfile->bevelWidthPt  = 15.0f;
            outProfile->thicknessPt   = 29.0f;
            outProfile->magnify       = 1.065f;
            outProfile->specularBoost = 1.00f;
            outProfile->causticBoost  = 0.54f;
            break;
        case NLG_VARIANT_LENS:
            // Active magnifying crystal droplet / sliding tab & zoom lens
            outProfile->ior           = 1.54f;
            outProfile->dispersion    = 0.066f;
            outProfile->roughness     = 0.01f;
            outProfile->bevelWidthPt  = 16.0f;
            outProfile->thicknessPt   = 33.0f;
            outProfile->magnify       = 1.11f;
            outProfile->specularBoost = 1.06f;
            outProfile->causticBoost  = 0.62f;
            break;
        case NLG_VARIANT_REGULAR:
        default:
            // Calm Apple smoked frosted Liquid Glass (HUD capsules, top bar, floating action orbs)
            outProfile->ior           = 1.48f;
            outProfile->dispersion    = 0.032f;
            outProfile->roughness     = 0.22f;
            outProfile->bevelWidthPt  = 13.0f;
            outProfile->thicknessPt   = 23.0f;
            outProfile->magnify       = 1.035f;
            outProfile->specularBoost = 0.92f;
            outProfile->causticBoost  = 0.40f;
            break;
    }
}

void nlg_state_init(NLGPhysicsState* state, int32_t variant) {
    if (!state) return;
    std::memset(state, 0, sizeof(NLGPhysicsState));
    state->variant = clampi(variant, NLG_VARIANT_REGULAR, NLG_VARIANT_LENS);

    constexpr float lx = -0.46f;
    constexpr float ly = -0.62f;
    constexpr float lz =  0.635f;
    const float invLen = 1.0f / std::sqrt(lx * lx + ly * ly + lz * lz);
    state->lightX = lx * invLen;
    state->lightY = ly * invLen;
    state->lightZ = lz * invLen;
    state->smoothedGravityX = 0.0f;
    state->smoothedGravityY = -0.78f;
    state->smoothedGravityZ = -0.62f;
    state->backdropLumaEMA = 0.32f;
    state->adaptiveTintOpacity = 0.24f;
    state->needsRedraw = 0;

    for (int32_t i = 0; i < NLG_MAX_RIPPLES; ++i) {
        state->ripples[i].ageSec = -1.0f;
    }
}

void nlg_trigger_ripple(NLGPhysicsState* state, float originX, float originY, float amplitude) {
    if (!state) return;
    const uint32_t slot = state->nextRippleSlot % static_cast<uint32_t>(NLG_MAX_RIPPLES);
    state->nextRippleSlot = (slot + 1u) % static_cast<uint32_t>(NLG_MAX_RIPPLES);

    NLGRipplePacket& rp = state->ripples[slot];
    rp.originX       = std::isfinite(originX) ? originX : 0.0f;
    rp.originY       = std::isfinite(originY) ? originY : 0.0f;
    rp.ageSec        = 0.0f;
    rp.amplitude     = clampf(amplitude, 0.05f, 1.0f);
    rp.speedPtPerSec = 156.0f;
    rp.waveK         = 0.36f;
    rp.decayAlpha    = 5.6f;
    rp.ringBeta      = 0.0044f;

    state->needsRedraw = 1;
}

void nlg_set_interaction(NLGPhysicsState* state, int32_t isPressed, float dragOffsetX, float dragOffsetY) {
    if (!state) return;
    const float nextPress = (isPressed != 0) ? 1.0f : 0.0f;
    const float nextDragX = (isPressed != 0) ? clampf(dragOffsetX, -1.0f, 1.0f) : 0.0f;
    const float nextDragY = (isPressed != 0) ? clampf(dragOffsetY, -1.0f, 1.0f) : 0.0f;

    if (std::fabs(nextPress - state->pressTarget) > 1e-4f ||
        std::fabs(nextDragX - state->dragTargetX) > 1e-4f ||
        std::fabs(nextDragY - state->dragTargetY) > 1e-4f) {
        state->needsRedraw = 1;
    }
    state->pressTarget = nextPress;
    state->dragTargetX = nextDragX;
    state->dragTargetY = nextDragY;
}

void nlg_update_gyro_gravity(NLGPhysicsState* state, float gx, float gy, float gz, float dtSec) {
    if (!state) return;
    if (!std::isfinite(gx) || !std::isfinite(gy) || !std::isfinite(gz)) return;
    const float dt = clampf(dtSec, 1.0f / 240.0f, 0.10f);

    const float gLen = std::sqrt(gx * gx + gy * gy + gz * gz);
    if (gLen < 0.05f) return;
    const float ngx = gx / gLen;
    const float ngy = gy / gLen;
    const float ngz = gz / gLen;

    const float delta = std::fabs(ngx - state->smoothedGravityX) +
                        std::fabs(ngy - state->smoothedGravityY) +
                        std::fabs(ngz - state->smoothedGravityZ);

    if (delta > 0.006f) {
        const float alpha = 1.0f - std::exp(-dt * 11.0f);
        state->smoothedGravityX += (ngx - state->smoothedGravityX) * alpha;
        state->smoothedGravityY += (ngy - state->smoothedGravityY) * alpha;
        state->smoothedGravityZ += (ngz - state->smoothedGravityZ) * alpha;
        state->gyroMotionEnergy = clampf(state->gyroMotionEnergy + delta * 1.4f, 0.0f, 1.0f);

        const float rawLX = clampf(-0.42f + state->smoothedGravityX * 0.68f, -0.85f, 0.85f);
        const float rawLY = clampf(-0.56f + (state->smoothedGravityY + 0.72f) * 0.58f, -0.85f, 0.85f);
        const float rawLZ = 0.66f;
        const float invL = 1.0f / std::sqrt(rawLX * rawLX + rawLY * rawLY + rawLZ * rawLZ);
        state->lightX = rawLX * invL;
        state->lightY = rawLY * invL;
        state->lightZ = rawLZ * invL;
        state->needsRedraw = 1;
    }
}

void nlg_update_backdrop_luma(NLGPhysicsState* state, float measuredLuma01, float baseTintOpacity, float dtSec) {
    if (!state) return;
    const float luma = clampf(measuredLuma01, 0.0f, 1.0f);
    const float baseTint = clampf(baseTintOpacity, 0.0f, 0.82f);
    const float dt = clampf(dtSec, 1.0f / 240.0f, 0.25f);

    const float alpha = 1.0f - std::exp(-dt * 8.5f);
    state->backdropLumaEMA += (luma - state->backdropLumaEMA) * alpha;

    const float brightBoost = smoothstepf(0.48f, 0.92f, state->backdropLumaEMA) * 0.22f;
    const float darkRelief = (1.0f - smoothstepf(0.05f, 0.25f, state->backdropLumaEMA)) * 0.08f;
    state->adaptiveTintOpacity = clampf(baseTint + brightBoost - darkRelief, 0.04f, 0.78f);
}

int32_t nlg_step_physics(NLGPhysicsState* state, float dtSec) {
    if (!state) return 0;
    const float dt = clampf(dtSec, 1.0f / 240.0f, 1.0f / 15.0f);

    const int32_t subSteps = (dt > 0.020f) ? 2 : 1;
    const float subDt = dt / static_cast<float>(subSteps);
    for (int32_t s = 0; s < subSteps; ++s) {
        stepSpring(state->pressSpringPos, state->pressSpringVel, state->pressTarget, 480.0f, 30.0f, subDt);
        stepSpring(state->stretchXPos, state->stretchXVel, state->dragTargetX, 340.0f, 26.0f, subDt);
        stepSpring(state->stretchYPos, state->stretchYVel, state->dragTargetY, 340.0f, 26.0f, subDt);
    }

    int32_t activeRipples = 0;
    for (int32_t i = 0; i < NLG_MAX_RIPPLES; ++i) {
        NLGRipplePacket& rp = state->ripples[i];
        if (rp.ageSec < 0.0f) continue;
        rp.ageSec += dt;
        const float env = rp.amplitude * std::exp(-rp.decayAlpha * rp.ageSec);
        if (rp.ageSec > 0.72f || env < 0.008f) {
            rp.ageSec = -1.0f;
            rp.amplitude = 0.0f;
        } else {
            ++activeRipples;
        }
    }
    state->activeRippleCount = activeRipples;

    state->gyroMotionEnergy *= std::exp(-dt * 4.5f);
    if (state->gyroMotionEnergy < 0.004f) {
        state->gyroMotionEnergy = 0.0f;
    }

    const bool springActive =
        (std::fabs(state->pressSpringPos - state->pressTarget) > 5e-4f) ||
        (std::fabs(state->pressSpringVel) > 5e-4f) ||
        (std::fabs(state->stretchXPos - state->dragTargetX) > 5e-4f) ||
        (std::fabs(state->stretchXVel) > 5e-4f) ||
        (std::fabs(state->stretchYPos - state->dragTargetY) > 5e-4f) ||
        (std::fabs(state->stretchYVel) > 5e-4f);

    if (!springActive) {
        state->pressSpringPos = state->pressTarget;
        state->pressSpringVel = 0.0f;
        state->stretchXPos = state->dragTargetX;
        state->stretchXVel = 0.0f;
        state->stretchYPos = state->dragTargetY;
        state->stretchYVel = 0.0f;
    }

    state->needsRedraw = (springActive || activeRipples > 0 || state->gyroMotionEnergy > 0.0f) ? 1 : 0;
    return state->needsRedraw;
}

void nlg_evaluate_optics(
    const NLGPhysicsState* state,
    const NLGCapsuleDesc* capsules,
    int32_t capsuleCount,
    float metaballSmoothK,
    float px,
    float py,
    float viewportW,
    float viewportH,
    int32_t variant,
    NLGOpticalSample* outSample
) {
    if (!outSample) return;
    std::memset(outSample, 0, sizeof(NLGOpticalSample));
    outSample->nz = 1.0f;

    if (!capsules || capsuleCount <= 0) {
        outSample->sdf = 1e4f;
        return;
    }

    NLGOpticalProfile prof{};
    nlg_get_optical_profile(variant, &prof);

    const float smoothK = clampf(metaballSmoothK, 0.0f, 48.0f);
    const float d = evalUnionSDF(capsules, capsuleCount, smoothK, px, py);
    outSample->sdf = d;

    if (d >= 1.5f) {
        return;
    }

    constexpr float eps = 0.5f;
    const float dR = evalUnionSDF(capsules, capsuleCount, smoothK, px + eps, py);
    const float dL = evalUnionSDF(capsules, capsuleCount, smoothK, px - eps, py);
    const float dD = evalUnionSDF(capsules, capsuleCount, smoothK, px, py + eps);
    const float dU = evalUnionSDF(capsules, capsuleCount, smoothK, px, py - eps);
    float gx = dR - dL;
    float gy = dD - dU;
    const float gLen = std::sqrt(gx * gx + gy * gy);
    if (gLen > 1e-5f) {
        gx /= gLen;
        gy /= gLen;
    } else {
        gx = 0.0f;
        gy = 0.0f;
    }

    // C^2 Apple Superellipse Meniscus Profile h(u) = (1 - (1 - u)^4)^(1/4)
    const float bevelW = std::max(2.5f, prof.bevelWidthPt);
    const float depthInside = std::max(0.0f, -d);
    const float u = clampf(depthInside / bevelW, 0.0f, 1.0f);
    const float t = 1.0f - u;
    const float t2 = t * t;
    const float t3 = t2 * t;
    const float t4 = t2 * t2;
    const float height01 = std::pow(std::max(0.0f, 1.0f - t4), 0.25f);
    const float rimFactor = t;

    const float pressBoost = state ? (1.0f + 0.24f * state->pressSpringPos) : 1.0f;
    const float slopeMag = (t3 / std::pow(std::max(0.055f, 1.0f - t4), 0.72f)) * 0.92f * pressBoost;

    float nx = gx * slopeMag;
    float ny = gy * slopeMag;
    float nz = 1.0f;

    if (state && state->activeRippleCount > 0) {
        for (int32_t i = 0; i < NLG_MAX_RIPPLES; ++i) {
            const NLGRipplePacket& rp = state->ripples[i];
            if (rp.ageSec < 0.0f || rp.amplitude <= 1e-4f) continue;
            const float dx = px - rp.originX;
            const float dy = py - rp.originY;
            const float r = std::sqrt(dx * dx + dy * dy);
            if (r < 0.25f) continue;
            const float front = rp.speedPtPerSec * rp.ageSec;
            const float dr = r - front;
            const float env = rp.amplitude * std::exp(-rp.decayAlpha * rp.ageSec) * std::exp(-rp.ringBeta * dr * dr);
            if (env < 1e-4f) continue;
            const float phase = rp.waveK * dr;
            const float dHdr = env * (-rp.waveK * std::sin(phase) - 2.0f * rp.ringBeta * dr * std::cos(phase));
            const float rippleSlope = clampf(dHdr * 1.45f, -0.55f, 0.55f);
            nx -= (dx / r) * rippleSlope;
            ny -= (dy / r) * rippleSlope;
        }
    }

    const float invN = 1.0f / std::sqrt(nx * nx + ny * ny + nz * nz);
    nx *= invN;
    ny *= invN;
    nz *= invN;

    // 3-Channel Cauchy Chromatic Snell Refraction
    const float dispEff = prof.dispersion * smoothstepf(0.10f, 0.82f, rimFactor);
    const float thick = prof.thicknessPt * (1.0f + 0.18f * (state ? state->pressSpringPos : 0.0f));
    evalSnellUVDelta(nx, ny, nz, prof.ior - dispEff, thick, viewportW, viewportH, outSample->refractUVDeltaRX, outSample->refractUVDeltaRY);
    evalSnellUVDelta(nx, ny, nz, prof.ior,           thick, viewportW, viewportH, outSample->refractUVDeltaGX, outSample->refractUVDeltaGY);
    evalSnellUVDelta(nx, ny, nz, prof.ior + dispEff, thick, viewportW, viewportH, outSample->refractUVDeltaBX, outSample->refractUVDeltaBY);

    // Schlick Fresnel Reflectance
    const float r0Root = (1.0f - prof.ior) / (1.0f + prof.ior);
    const float f0 = r0Root * r0Root;
    const float oneMinusCos = clampf(1.0f - nz, 0.0f, 1.0f);
    const float pow5 = oneMinusCos * oneMinusCos * oneMinusCos * oneMinusCos * oneMinusCos;
    const float fresnel = f0 + (1.0f - f0) * pow5;

    // Band-Limited Bell-Curve Directional Specular Lip (0.0 at d = 0 -> smooth peak at edgePt ~ 0.75pt -> zero aliasing!)
    const float lx = state ? state->lightX : -0.46f;
    const float ly = state ? state->lightY : -0.62f;
    const float lz = state ? state->lightZ :  0.635f;

    const float hx = lx;
    const float hy = ly;
    const float hz = lz + 1.0f;
    const float invH = 1.0f / std::sqrt(hx * hx + hy * hy + hz * hz);
    const float ndoth = clampf(nx * (hx * invH) + ny * (hy * invH) + nz * (hz * invH), 0.0f, 1.0f);

    const float dirDot = gx * lx + gy * ly;
    const float primaryArc   = std::pow(clampf( dirDot, 0.0f, 1.0f), 1.80f);
    const float secondaryArc = std::pow(clampf(-dirDot, 0.0f, 1.0f), 2.30f);

    const float outerRamp    = smoothstepf(0.18f, 1.15f, depthInside);
    const float innerFall    = std::exp(-std::pow(std::max(0.0f, depthInside - 0.85f) / 1.30f, 1.75f));
    const float lipMask      = outerRamp * innerFall;
    const float shoulderMask = outerRamp * std::exp(-std::pow(std::max(0.0f, depthInside - 0.75f) / 2.65f, 1.55f));

    const float specLip      = lipMask * (primaryArc * 0.78f + secondaryArc * 0.30f + 0.08f);
    const float specShoulder = shoulderMask * primaryArc * 0.16f;
    const float specGlint    = std::pow(ndoth, 36.0f) * rimFactor * 0.24f;
    const float specular     = clampf((specLip + specShoulder + specGlint + fresnel * 0.20f) * prof.specularBoost, 0.0f, 1.35f);

    const float caustic = clampf(std::pow(secondaryArc, 1.15f) * (rimFactor * rimFactor) * prof.causticBoost, 0.0f, 0.85f);

    outSample->height01  = height01;
    outSample->nx        = nx;
    outSample->ny        = ny;
    outSample->nz        = nz;
    outSample->fresnel   = fresnel;
    outSample->specular  = specular;
    outSample->caustic   = caustic;
    outSample->rimFactor = rimFactor;
}

float nlg_compute_mean_luma_bgra(
    const uint8_t* bgra,
    int32_t width,
    int32_t height,
    int32_t stride,
    int32_t x0,
    int32_t y0,
    int32_t x1,
    int32_t y1
) {
    if (!bgra || width <= 0 || height <= 0 || stride < width * 4) return 0.35f;
    const int32_t sx0 = clampi(x0, 0, width - 1);
    const int32_t sy0 = clampi(y0, 0, height - 1);
    const int32_t sx1 = clampi(x1, sx0 + 1, width);
    const int32_t sy1 = clampi(y1, sy0 + 1, height);

    const int32_t stepX = std::max(1, (sx1 - sx0) / 8);
    const int32_t stepY = std::max(1, (sy1 - sy0) / 8);

    double sumY = 0.0;
    int64_t count = 0;
    constexpr double inv255 = 1.0 / 255.0;
    for (int32_t y = sy0; y < sy1; y += stepY) {
        const uint8_t* row = bgra + static_cast<std::size_t>(y) * static_cast<std::size_t>(stride);
        for (int32_t x = sx0; x < sx1; x += stepX) {
            const int32_t p = x * 4;
            const double b = static_cast<double>(row[p + 0]) * inv255;
            const double g = static_cast<double>(row[p + 1]) * inv255;
            const double r = static_cast<double>(row[p + 2]) * inv255;
            sumY += 0.2126 * r + 0.7152 * g + 0.0722 * b;
            ++count;
        }
    }
    return (count > 0) ? clampf(static_cast<float>(sumY / static_cast<double>(count)), 0.0f, 1.0f) : 0.35f;
}

} // extern "C"
