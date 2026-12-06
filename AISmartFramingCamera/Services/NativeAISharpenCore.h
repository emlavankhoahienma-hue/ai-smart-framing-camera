//
//  NativeAISharpenCore.h
//  AISmartFramingCamera
//
//  C-ABI header for the Align Studio C++20 AI Photo Sharpening, Optical Deconvolution,
//  Detail Fusion, and Monochrome Optical Edge-Priority Reveal Engine.
//
//  Bridged to Swift via `@_silgen_name` in NativeAISharpenBridge.swift (no bridging header edit).
//  All pixel buffers use 8-bit BGRA (kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little).
//

#ifndef NATIVE_AI_SHARPEN_CORE_H
#define NATIVE_AI_SHARPEN_CORE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Normalized top-left box in [0, 1].
typedef struct NASNormBox {
    float x;
    float y;
    float w;
    float h;
} NASNormBox;

// Blur classification returned by Gemini Vision optical diagnostics.
enum NASBlurType : int32_t {
    NASBlurTypeNone = 0,
    NASBlurTypeDefocus = 1,
    NASBlurTypeMotion = 2,
    NASBlurTypeSoftLens = 3,
    NASBlurTypeMixed = 4
};

// Parameters for Tier-1 AI Image-to-Image -> Full-Resolution Detail Fusion.
typedef struct NASFusionParams {
    float detailStrength;          // 0.0 .. 1.35 (default 0.92)
    float hallucinationGateMinNCC; // 0.15 .. 0.85 (default 0.36)
    float hallucinationGateFullNCC;// 0.45 .. 0.95 (default 0.68)
    float maxLumaDelta;            // 0.04 .. 0.35 (default 0.16)
    float maxHaloOvershoot;        // 0.01 .. 0.12 (default 0.055)
    float noiseFloor;              // 0.002 .. 0.06 (default 0.014)
    int32_t skinBoxCount;          // 0 .. 4
    NASNormBox skinBoxes[4];
} NASFusionParams;

// Parameters for Tier-2 Gemini-Guided Optical Deconvolution & Multi-Scale Restoration.
typedef struct NASRestoreParams {
    int32_t blurType;              // NASBlurType
    float blurSeverity;            // 0.0 .. 1.0
    float defocusRadiusPx;         // 0.0 .. 3.0 (calibrated at 768px analysis width)
    float motionAngleDeg;          // 0.0 .. 180.0 (degrees, 0 = horizontal)
    float motionLengthPx;          // 0.0 .. 8.0 (calibrated at 768px analysis width)
    float noiseLevel;              // 0.0 .. 1.0
    float detailGain;              // 0.0 .. 1.0
    float microContrast;           // 0.0 .. 1.0
    int32_t hasSkin;               // 0 or 1
    int32_t skinBoxCount;          // 0 .. 4
    NASNormBox skinBoxes[4];
    int32_t focusBoxCount;         // 0 .. 4
    NASNormBox focusBoxes[4];
} NASRestoreParams;

// Diagnostics returned by fusion or optical restoration.
typedef struct NASMetrics {
    float inputSharpness;          // Mean Sobel edge energy before processing
    float outputSharpness;         // Mean Sobel edge energy after processing
    float sharpnessGainRatio;      // outputSharpness / max(inputSharpness, eps)
    float meanCoherence;           // Mean NCC coherence (1.0 for pure optical restore)
    float rejectedHallucinationFrac;// Fraction of pixels rejected by hallucination gate [0..1]
    float meanChromaDrift;         // Mean |Cb/Cr| drift (target < 0.004)
    float elapsedMs;               // Wall-clock processing time in milliseconds
} NASMetrics;

// Opaque handle for the 60 FPS monochrome optical edge-priority reveal compositor.
typedef struct NASRevealContext NASRevealContext;

// Tier-1: Fuse AI-sharpened detail (typically ~1K from Gemini Image model) onto full-res original BGRA.
// Preserves 100% original resolution & chrominance, rejects hallucinations via patch NCC, clamps halos.
// Returns 1 on success, 0 on invalid arguments.
int32_t nas_fuse_ai_detail_bgra(
    const uint8_t* origBGRA,
    int32_t origWidth,
    int32_t origHeight,
    int32_t origStride,
    const uint8_t* aiBGRA,
    int32_t aiWidth,
    int32_t aiHeight,
    int32_t aiStride,
    const NASFusionParams* params,
    uint8_t* dstBGRA,
    int32_t dstStride,
    NASMetrics* outMetrics
);

// Tier-2: Tile-based Gemini-guided optical restoration (bilateral noise cleanup + damped directional/disk
// Richardson-Lucy deconvolution + 3-scale structure-adaptive Laplacian + skin protection + anti-halo clamp).
// Peak extra RAM is bounded to ~18 MB regardless of 12MP or 48MP resolution.
// Returns 1 on success, 0 on invalid arguments.
int32_t nas_optical_restore_bgra(
    const uint8_t* srcBGRA,
    int32_t width,
    int32_t height,
    int32_t srcStride,
    const NASRestoreParams* params,
    uint8_t* dstBGRA,
    int32_t dstStride,
    NASMetrics* outMetrics
);

// Creates a lightweight reveal compositor context for display-proxy BGRA images (e.g. <= 1080px).
// Precomputes the 8-bit Optical Edge-Priority Contour Field centered on (focalX, focalY) in [0, 1].
// Copies pixel buffers internally so caller buffers may be freed immediately after creation.
// Returns NULL on invalid input or allocation failure.
NASRevealContext* nas_reveal_create(
    const uint8_t* origBGRA,
    const uint8_t* sharpBGRA,
    int32_t width,
    int32_t height,
    int32_t stride,
    float focalX,
    float focalY
);

// Renders a single 60 FPS reveal frame at normalized progress in [0.0, 1.0].
// Uses pure fixed-point integer math + precomputed smoothstep LUT + subtle pure monochrome luma crest.
// Returns 1 on success, 0 on invalid arguments.
int32_t nas_reveal_render_frame(
    const NASRevealContext* ctx,
    float progress,
    uint8_t* dstBGRA,
    int32_t dstStride
);

// Releases all memory owned by the reveal compositor context. Safe to pass NULL.
void nas_reveal_destroy(NASRevealContext* ctx);

// Opaque handle for the 60 FPS Monochrome Dust-to-Focus Dissolve effect (for AI Brush Erase / Edit).
typedef struct NASMaskDustContext NASMaskDustContext;

// Creates a waiting + resolve optical particle compositor strictly confined to `maskAlpha > 0`.
// `editedBGRA` may be NULL at creation (waiting state) and supplied later via `nas_mask_dust_set_target`.
NASMaskDustContext* nas_mask_dust_create(
    const uint8_t* origBGRA,
    const uint8_t* maskAlpha,
    int32_t width,
    int32_t height,
    int32_t bgraStride,
    int32_t maskStride
);

// Supplies the composited AI-edited BGRA frame when the cloud request completes.
// Returns 1 on success, 0 on invalid arguments.
int32_t nas_mask_dust_set_target(
    NASMaskDustContext* ctx,
    const uint8_t* editedBGRA,
    int32_t editedStride
);

// Renders a 60 FPS monochrome organic crystalline dust waiting frame at `timeSec >= 0`.
// Pixels outside `maskAlpha` are bit-exact copies of `origBGRA`.
int32_t nas_mask_dust_render_waiting(
    const NASMaskDustContext* ctx,
    float timeSec,
    uint8_t* dstBGRA,
    int32_t dstStride
);

// Renders a 60 FPS Dust-to-Focus Dissolve frame at `progress` in [0.0, 1.0],
// collapsing particles smoothly from the outer mask rim inward to reveal `editedBGRA`.
int32_t nas_mask_dust_render_resolve(
    const NASMaskDustContext* ctx,
    float progress,
    float timeSec,
    uint8_t* dstBGRA,
    int32_t dstStride
);

// Releases all memory owned by the mask dust context. Safe to pass NULL.
void nas_mask_dust_destroy(NASMaskDustContext* ctx);

#ifdef __cplusplus
}
#endif

#endif // NATIVE_AI_SHARPEN_CORE_H
