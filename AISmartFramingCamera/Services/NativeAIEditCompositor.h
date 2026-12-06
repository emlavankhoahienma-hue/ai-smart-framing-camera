//
//  NativeAIEditCompositor.h
//  AISmartFramingCamera
//
//  C-ABI header for Align Studio's C++20 Surgical Masked AI Edit Engine:
//    1. Context-Aware Smart Crop planning (expands brush mask with 40%+ context halo & clean AI aspect ratio)
//    2. 5-Layer Surgical Registration & Compositing:
//       - Layer 1: Catmull-Rom resolution & aspect reconciliation
//       - Layer 2: Multi-scale coarse-to-fine sub-pixel (dx, dy, scaleX, scaleY) alignment on Unmasked Context Ring
//       - Layer 3: Unmasked Context Ring ZNCC Hallucination / Drift Validator
//       - Layer 4: Boundary YCbCr exposure/chroma matching + authentic sensor grain synthesis
//       - Layer 5: 4-Level Multi-Band Laplacian Pyramid Blending + bit-exact outside-mask preservation
//
//  Bridged to Swift via `@_silgen_name` in NativeAIEditCompositorBridge.swift (no bridging header edit).
//

#ifndef NATIVE_AI_EDIT_COMPOSITOR_H
#define NATIVE_AI_EDIT_COMPOSITOR_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct NAECSmartCropPlan {
    int32_t cropX;
    int32_t cropY;
    int32_t cropW;
    int32_t cropH;
    int32_t sendW;
    int32_t sendH;
    float maskCoverageFrac;
    float maskCenterNormX; // Normalized [0,1] inside full image
    float maskCenterNormY; // Normalized [0,1] inside full image
} NAECSmartCropPlan;

typedef struct NAECCompositeParams {
    float minRingNCC;          // Reject AI output if unmasked context ring ZNCC < threshold (default 0.42)
    float maxShiftFrac;        // Max allowed fractional shift search (default 0.08)
    float maxScaleDeviation;   // Max allowed scale deviation search (default 0.12)
    int32_t featherRadiusPx;   // 0 = auto (clamp(minSide/48, 5, 18))
    int32_t enableAlignment;   // 1 = run coarse-to-fine unmasked ring alignment
    int32_t enableColorMatch;  // 1 = match boundary luminance & white balance
    int32_t enableGrainMatch;  // 1 = synthesize matching camera sensor micro-grain
    int32_t isEraseMode;       // 1 = stronger color/texture continuity for object removal
} NAECCompositeParams;

typedef struct NAECDiagnostics {
    float ringNCC;             // Final ZNCC measured on unmasked outer ring [-1..1]
    float shiftX;              // Detected horizontal shift in crop pixels
    float shiftY;              // Detected vertical shift in crop pixels
    float scaleX;              // Detected horizontal scale factor (~1.0)
    float scaleY;              // Detected vertical scale factor (~1.0)
    float boundaryColorDeltaY; // Luminance shift compensated at boundary
    int32_t passedGate;        // 1 = valid & composited, 0 = rejected (dst filled with untouched orig)
    float elapsedMs;           // Total wall-clock time in ms
} NAECDiagnostics;

// Computes an optimal context-aware crop rect and AI send resolution (multiple of 64, 512..maxAISide)
// from an 8-bit brush mask (`maskAlpha`, 0 = keep original, >8 = edit).
// Returns 1 on success, 0 if mask is empty or inputs are invalid.
int32_t naec_compute_smart_crop(
    const uint8_t* maskAlpha,
    int32_t imgWidth,
    int32_t imgHeight,
    int32_t maskStride,
    int32_t maxAISide,
    NAECSmartCropPlan* outPlan
);

// Runs the 5-Layer Surgical Registration & 4-Level Multi-Band Laplacian Pyramid Compositor.
// Accepts AI output of ANY dimensions (`aiWidth` x `aiHeight`) and aligns/blends strictly inside `maskAlpha`,
// guaranteeing bit-exact preservation of all original pixels outside the feathered mask support.
// Returns 1 on execution (check `outDiag->passedGate` for NCC consistency verdict), 0 on invalid arguments.
int32_t naec_align_and_composite_patch_bgra(
    const uint8_t* origCropBGRA,
    int32_t cropWidth,
    int32_t cropHeight,
    int32_t origStride,
    const uint8_t* maskAlpha,
    int32_t maskStride,
    const uint8_t* aiResultBGRA,
    int32_t aiWidth,
    int32_t aiHeight,
    int32_t aiStride,
    const NAECCompositeParams* params,
    uint8_t* dstCropBGRA,
    int32_t dstStride,
    NAECDiagnostics* outDiag
);

typedef struct NAECInsideMaskMetrics {
    float insideNCC;      // ZNCC of luminance strictly inside painted mask [-1..1]
    float insideMAD;      // Mean max-channel RGB absolute diff inside mask [0..1]
    float insideP90Diff;  // 90th-percentile max-channel RGB diff inside mask [0..1]
    float origInsideStd;  // Original luminance stddev inside mask [0..1]
    int32_t didNotErase;  // 1 = AI returned object practically unchanged (no-op), 0 = genuinely edited
} NAECInsideMaskMetrics;

// Physically obliterates masked pixels via Multi-Scale Harmonic Boundary Diffusion (coarse-to-fine
// pyramid + Gauss-Seidel SOR relaxation from the unmasked boundary inward). Produces a natural
// background-colored smooth fill with zero neon mask color bleed and bit-exact untouched exterior.
// Used as Pass-2 / Visionless Erase input so instruction-based diffusion models CANNOT keep the object.
// Returns 1 on success, 0 on invalid arguments.
int32_t naec_prefill_erase_hole_bgra(
    const uint8_t* origCropBGRA,
    int32_t cropWidth,
    int32_t cropHeight,
    int32_t origStride,
    const uint8_t* maskAlpha,
    int32_t maskStride,
    int32_t dilatePx,
    uint8_t* dstCropBGRA,
    int32_t dstStride
);

// Measures objective pixel change strictly inside the brushed mask (`maskAlpha > 32`) between
// `origCropBGRA` and an aligned/composited `editedCropBGRA` to detect AI no-op responses where
// the model ignored the erase request and returned a VAE re-encoded copy of the same object.
// Returns 1 on success, 0 on invalid arguments.
int32_t naec_measure_inside_mask_change_bgra(
    const uint8_t* origCropBGRA,
    const uint8_t* editedCropBGRA,
    int32_t cropWidth,
    int32_t cropHeight,
    int32_t origStride,
    int32_t editedStride,
    const uint8_t* maskAlpha,
    int32_t maskStride,
    NAECInsideMaskMetrics* outMetrics
);

#ifdef __cplusplus
}
#endif

#endif // NATIVE_AI_EDIT_COMPOSITOR_H
