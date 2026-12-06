//
//  NativeLiquidGlassCore.h
//  AISmartFramingCamera
//
//  C-ABI header for Align Studio's C++20 Liquid Glass Optical & Fluid Physics Core.
//  Active strictly on iOS 17–18 (iOS 26+ delegates 100% natively to Apple's `.glassEffect` / `GlassEffectContainer`).
//
//  Implements exact, zero-allocation physical math:
//    1. Continuous Squircle / Rounded-Rect SDF + Polynomial Smooth-Min Metaball Union (`smin`)
//    2. C^1 Convex Meniscus Lens Heightfield (flat optically crisp center + curved refractive rim)
//    3. 3D Snell's Law Ray Refraction + Subtle BK7-Style Cauchy Chromatic Dispersion (R/G/B IOR split)
//    4. Schlick Fresnel Reflection + CoreMotion Gyro-Coupled Dual Studio Specular + Internal Caustic Counter-Rim
//    5. 2nd-Order Spring Squish Dynamics + 2D Analytic Damped Capillary Water Ripples + Idle Sleep Governor
//
//  Bridged to Swift via `@_silgen_name` in NativeLiquidGlassBridge.swift (zero bridging-header edits).
//

#ifndef NATIVE_LIQUID_GLASS_CORE_H
#define NATIVE_LIQUID_GLASS_CORE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    NLG_MAX_CAPSULES = 8,
    NLG_MAX_RIPPLES  = 4
};

enum {
    NLG_VARIANT_REGULAR = 0, // Balanced frosted HUD pill / toolbar glass
    NLG_VARIANT_CLEAR   = 1, // Crystal-clear liquid glass with vivid rim refraction
    NLG_VARIANT_LENS    = 2  // Active magnifying liquid droplet / interactive loupe
};

typedef struct NLGCapsuleDesc {
    float centerX;      // Local point X inside container
    float centerY;      // Local point Y inside container
    float halfW;        // Half-width in points
    float halfH;        // Half-height in points
    float cornerRadius; // Corner radius in points (clamped <= min(halfW, halfH))
    float activeWeight; // 0 = regular element, 1 = active lens highlight boost
    float pad0;
    float pad1;
} NLGCapsuleDesc;

typedef struct NLGRipplePacket {
    float originX;       // Local touch X in points
    float originY;       // Local touch Y in points
    float ageSec;        // Elapsed seconds since trigger (< 0 means inactive)
    float amplitude;     // Initial slope amplitude [0..1]
    float speedPtPerSec; // Radial wave front propagation speed (pt/s)
    float waveK;         // Spatial angular wave number (rad/pt)
    float decayAlpha;    // Temporal exponential damping (1/s)
    float ringBeta;      // Gaussian envelope inverse width squared (1/pt^2)
} NLGRipplePacket;

typedef struct NLGPhysicsState {
    // 1. Touch spring squish & drag elasticity
    float pressSpringPos;   // [0..1.15] smoothed press factor
    float pressSpringVel;
    float pressTarget;      // 0 or 1
    float stretchXPos;      // [-1..1] subtle horizontal gel elongation
    float stretchXVel;
    float stretchYPos;      // [-1..1] subtle vertical gel elongation
    float stretchYVel;
    float dragTargetX;      // Normalized drag target [-1..1]
    float dragTargetY;

    // 2. CoreMotion gravity-coupled studio light direction (unit vector)
    float lightX;
    float lightY;
    float lightZ;
    float smoothedGravityX;
    float smoothedGravityY;
    float smoothedGravityZ;
    float gyroMotionEnergy; // Decaying motion energy to trigger automatic idle sleep

    // 3. Adaptive backdrop luminance contrast (EMA smoothed)
    float backdropLumaEMA;     // [0..1]
    float adaptiveTintOpacity; // Effective neutral smoke opacity [0.04..0.78]

    // 4. Analytic 2D damped capillary water ripple ring pool
    NLGRipplePacket ripples[NLG_MAX_RIPPLES];
    int32_t activeRippleCount;
    uint32_t nextRippleSlot;

    // 5. Power & idle sleep governor
    int32_t variant;
    int32_t needsRedraw; // 1 = animate next display tick, 0 = safe to pause CADisplayLink (0% idle GPU!)
} NLGPhysicsState;

typedef struct NLGOpticalProfile {
    float ior;            // Base index of refraction (1.333 water .. 1.50 crystal)
    float dispersion;     // Subtle Cauchy RGB delta-n (0.018 .. 0.044)
    float roughness;      // Frosted blur mix [0 = crystal clear .. 1 = full frosted]
    float bevelWidthPt;   // Curved meniscus rim width in points
    float thicknessPt;    // Virtual glass slab optical thickness in points
    float magnify;        // Subtle center optical magnification (1.0 .. 1.08)
    float specularBoost;  // Grazing Fresnel specular intensity multiplier
    float causticBoost;   // Internal opposite-rim caustic glow multiplier
} NLGOpticalProfile;

typedef struct NLGOpticalSample {
    float sdf;              // Signed distance in points (< 0 inside glass)
    float height01;         // Normalized meniscus dome height [0..1]
    float nx;               // Unit surface normal X
    float ny;               // Unit surface normal Y
    float nz;               // Unit surface normal Z
    float refractUVDeltaRX; // Red channel Snell UV displacement X
    float refractUVDeltaRY; // Red channel Snell UV displacement Y
    float refractUVDeltaGX; // Green channel Snell UV displacement X
    float refractUVDeltaGY; // Green channel Snell UV displacement Y
    float refractUVDeltaBX; // Blue channel Snell UV displacement X
    float refractUVDeltaBY; // Blue channel Snell UV displacement Y
    float fresnel;          // Schlick Fresnel reflectance [F0..1]
    float specular;         // Directional + gyro grazing specular highlight
    float caustic;          // Internal meniscus caustic counter-rim glow
    float rimFactor;        // 0 = flat readable interior, 1 = curved outer meniscus edge
} NLGOpticalSample;

// Returns calibrated physical optical parameters for `variant` (NLG_VARIANT_*).
void nlg_get_optical_profile(int32_t variant, NLGOpticalProfile* outProfile);

// Initializes a zero-allocation NLGPhysicsState with default top-left studio lighting.
void nlg_state_init(NLGPhysicsState* state, int32_t variant);

// Spawns an analytic 2D damped capillary water ripple at local point `(originX, originY)`.
void nlg_trigger_ripple(NLGPhysicsState* state, float originX, float originY, float amplitude);

// Updates interactive press/drag target (`dragOffsetX/Y` normalized in [-1, 1]).
void nlg_set_interaction(NLGPhysicsState* state, int32_t isPressed, float dragOffsetX, float dragOffsetY);

// Feeds gravity vector `(gx, gy, gz)` from CoreMotion to smoothly glide the specular studio light.
void nlg_update_gyro_gravity(NLGPhysicsState* state, float gx, float gy, float gz, float dtSec);

// Smoothly adapts neutral glass smoke opacity against measured underlying backdrop luminance [0..1].
void nlg_update_backdrop_luma(NLGPhysicsState* state, float measuredLuma01, float baseTintOpacity, float dtSec);

// Advances springs, ripples, and gyro decay by `dtSec` (clamped safely to [1/240, 1/15]s).
// Returns 1 if continuous display refresh is still needed, or 0 when settled (safe to pause CADisplayLink).
int32_t nlg_step_physics(NLGPhysicsState* state, float dtSec);

// Evaluates exact analytic SDF, smooth-min metaball union, meniscus normal, 3-channel Cauchy Snell
// refraction, Schlick Fresnel, gyro specular, and internal caustics at local point `(px, py)`.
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
);

// Fast average BT.709 luminance sampler over a rectangular sub-region of a BGRA backdrop thumbnail.
float nlg_compute_mean_luma_bgra(
    const uint8_t* bgra,
    int32_t width,
    int32_t height,
    int32_t stride,
    int32_t x0,
    int32_t y0,
    int32_t x1,
    int32_t y1
);

#ifdef __cplusplus
}
#endif

#endif // NATIVE_LIQUID_GLASS_CORE_H
