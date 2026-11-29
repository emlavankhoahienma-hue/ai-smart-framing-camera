#ifndef NATIVE_OPTICS_CORE_H
#define NATIVE_OPTICS_CORE_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

// ============================================================================
// 1. 0.5x Rectilinear-Conformal Ultra-Wide Optical Engine (C++20 + ARM64 NEON)
// ============================================================================

typedef struct NOCUltraWideSceneMetrics {
    float architecturalLineStrength; // [0..1] density of straight vertical/horizontal lines
    float peripheralDetailDensity;   // [0..1] edge energy in outer 30% band
    float recommendedK;              // Optimal hyperbolic rectilinear parameter k (zero barrel bend)
} NOCUltraWideSceneMetrics;

typedef struct NOCHorizonTransformParams {
    float rollRadians;
    float zoomScale;
    float shakeNormX;
    float shakeNormY;
} NOCHorizonTransformParams;

// Analyze downsampled BGRA frame in C++ NEON to adapt 0.5x rectilinear strength cleanly
NOCUltraWideSceneMetrics noc_uw_analyze_scene_bgra(
    const uint8_t* srcBase,
    int32_t width,
    int32_t height,
    int32_t rowBytes
);

// Build a C-infinity isotropic hyperbolic-rectilinear 2D UV + Jacobian sharpening mesh.
// outMeshRGBA32F must have size meshW * meshH * 4 floats:
//   [0] = srcU in [0, 1]
//   [1] = srcV in [0, 1]
//   [2] = jacobianSharpenBoost in [0, 1]
//   [3] = subtleOpticalVignette in [0.90, 1.0]
// Guarantees:
//   - Vertical straight lines remain 100% straight (zero fisheye barrel bending)
//   - Horizontal straight lines remain 100% straight
//   - Exact 1:1 center aspect ratio (zero egg-shaped faces)
//   - Exact [0, 1] boundary mapping (zero black borders, zero corner clipping)
void noc_uw_build_rectilinear_mesh(
    float zoomFactor,
    float imageAspect,
    float architecturalRigidity,
    int32_t meshW,
    int32_t meshH,
    float* outMeshRGBA32F
);

// High-precision C++20 NEON 6x6 Lanczos-3 windowed sinc resampling + anti-ringing +
// optional Horizon Lock for full-resolution still 0.5x photos.
// Processes rows [rowStart, rowEnd) so caller can dispatch parallel tiles across CPU cores.
void noc_uw_render_lanczos3_rgba8_rows(
    const uint8_t* srcRGBA,
    int32_t srcWidth,
    int32_t srcHeight,
    int32_t srcRowBytes,
    uint8_t* dstRGBA,
    int32_t dstWidth,
    int32_t dstHeight,
    int32_t dstRowBytes,
    float zoomFactor,
    float architecturalRigidity,
    NOCHorizonTransformParams horizon,
    int32_t rowStart,
    int32_t rowEnd
);

// Jacobian-guided micro-contrast & optical peripheral sharpness restoration pass (C++20 NEON)
// Processes rows [rowStart, rowEnd) from intermediate buffer into final output buffer.
void noc_uw_restore_edge_clarity_rgba8_rows(
    const uint8_t* srcRGBA,
    int32_t width,
    int32_t height,
    int32_t srcRowBytes,
    uint8_t* dstRGBA,
    int32_t dstRowBytes,
    float zoomFactor,
    float architecturalRigidity,
    int32_t rowStart,
    int32_t rowEnd
);

// ============================================================================
// 2. Ultra Sharp Multi-Frame Super-Resolution C++20 NEON Core
// ============================================================================

// Exact 16-byte memory layout matching Metal's TileMotionVector
typedef struct NOCTileMotionVector {
    float dx;
    float dy;
    float sadError;
    uint32_t isInvalid;
} NOCTileMotionVector;

typedef struct NOCMotionFieldStats {
    float validTileRatio;      // Fraction of tiles passing block matching + global consensus
    float meanAlignmentError;  // Average normalized SAD error over valid tiles
    float globalShiftX;        // Fitted global camera translation X (px)
    float globalShiftY;        // Fitted global camera translation Y (px)
    bool isReliable;           // False if extreme shake / mismatch -> reject frame safely
} NOCMotionFieldStats;

// Center-weighted Sobel Tenengrad + Laplacian optical focus metric (C++20 NEON)
float noc_us_evaluate_sharpness_bgra(
    const uint8_t* srcBase,
    int32_t width,
    int32_t height,
    int32_t rowBytes
);

float noc_us_evaluate_sharpness_luma(
    const uint8_t* lumaBase,
    int32_t width,
    int32_t height,
    int32_t rowBytes
);

// Robust Huber-IRLS global affine camera motion fit + 3x3 spatial median outlier repair
// operating directly in-place on Metal's shared Level-0 TileMotionVector buffer.
NOCMotionFieldStats noc_us_regularize_motion_field(
    NOCTileMotionVector* tileVectors,
    int32_t numTilesX,
    int32_t numTilesY
);

// Estimate adaptive per-frame sensor noise sigma from the 128-bin residual MAD histogram
float noc_us_estimate_mad_sigma(
    const uint32_t* histogram128,
    uint32_t validSampleCount,
    float isoValue
);

// Flat scalar/pointer C-ABI entry points for direct Swift @_silgen_name binding
void noc_uw_analyze_scene_bgra_out(
    const uint8_t* srcBase,
    int32_t width,
    int32_t height,
    int32_t rowBytes,
    float* outArchStrength,
    float* outPeriphDensity,
    float* outRecommendedK
);

void noc_uw_render_lanczos3_rgba8_rows_flat(
    const uint8_t* srcRGBA,
    int32_t srcWidth,
    int32_t srcHeight,
    int32_t srcRowBytes,
    uint8_t* dstRGBA,
    int32_t dstWidth,
    int32_t dstHeight,
    int32_t dstRowBytes,
    float zoomFactor,
    float architecturalRigidity,
    float rollRadians,
    float zoomScale,
    float shakeNormX,
    float shakeNormY,
    int32_t rowStart,
    int32_t rowEnd
);

bool noc_us_regularize_motion_field_out(
    void* tileVectorsRaw,
    int32_t numTilesX,
    int32_t numTilesY,
    float* outValidTileRatio,
    float* outMeanAlignmentError,
    float* outGlobalShiftX,
    float* outGlobalShiftY
);

// Resolve analytical C-infinity rectilinear parameters (k, 1/tanh(k), progress) for GPU shader
void noc_uw_resolve_params_out(
    float zoomFactor,
    float architecturalRigidity,
    float* outK,
    float* outInvTanhK,
    float* outProgress
);

// Compute robust photometric exposure matching (gain, bias) mapping secBGRA brightness -> refBGRA
void noc_us_match_exposure_bgra_out(
    const uint8_t* refBGRA,
    const uint8_t* secBGRA,
    int32_t width,
    int32_t height,
    int32_t refRowBytes,
    int32_t secRowBytes,
    float* outGain,
    float* outBias
);

// Multi-core C++20 edge-preserving bilateral optical clarity & shadow-safe tone preservation (BGRA8)
void noc_us_enhance_superres_bgra_rows(
    const uint8_t* srcBGRA,
    int32_t width,
    int32_t height,
    int32_t srcRowBytes,
    uint8_t* dstBGRA,
    int32_t dstRowBytes,
    float clarityStrength,
    float shadowRecovery,
    int32_t rowStart,
    int32_t rowEnd
);

// ============================================================================
// 3. Sub-Pixel Perspective & Curved QR Border Refiner (C++20 NEON, Zero Heap)
// ============================================================================
// Refines Vision's 4 perspective barcode corners (`inQuadXY8`: tl, tr, br, bl in patch pixels)
// against an 8-bit grayscale crop (`luma`, <= 320x320) via normal-ray Scharr 1D gradient,
// parabolic sub-pixel peak snapping, deterministic RANSAC consensus, and optional quadratic
// curve fitting for curved cups/bottles/packages, then expands uniformly outward by
// `quietZoneExpandFraction` (e.g. 0.028 = 2.8% thin quiet-zone sticker margin).
//
// Zero dynamic allocation (100% stack buffers -> guaranteed 0-byte memory leak).
// Always writes valid `outQuadXY8` (4 corners) and `outCtrlXY8` (4 quadratic Bezier mid-edge
// control points). Returns true when C++ sub-pixel refinement passed confidence gates.
bool noc_qr_refine_contour_luma(
    const uint8_t* luma,
    int32_t width,
    int32_t height,
    int32_t rowBytes,
    const float* inQuadXY8,
    float quietZoneExpandFraction,
    float* outQuadXY8,
    float* outCtrlXY8,
    float* outConfidence,
    bool* outUsedCurve
);

// Ultra-fast zero-heap C++20 barcode / QR high-frequency transition pre-screen (< 0.25ms on 224x224 luma).
// Distinguishes crisp alternating dark/light 1D/2D barcode modules (even tiny, dim, or inverted)
// from smooth real-world foreground objects (cups, faces, pets, sky, furniture) so long-pressing
// non-QR photos skips expensive multi-pass CoreImage barcode crops and lifts subjects immediately.
bool noc_qr_estimate_barcode_likelihood_luma(
    const uint8_t* luma,
    int32_t width,
    int32_t height,
    int32_t rowBytes,
    float* outScore
);

// ============================================================================
// 4. High-Accuracy Optical OCR Line Restoration & VietOCR NEON Decoder (C++20)
// ============================================================================

// Rectifies a skewed/perspective text line quad (in local RGBA/BGRA crop pixels)
// via exact 4-point projective homography into an upright grayscale strip (`dstLuma`),
// detects & inverts white-on-black dark-mode text, normalizes uneven shadows via
// 2D integral-image illumination division, and enhances micro-diacritic contrast
// (preserving 1-2px Vietnamese hooks, breves, circumflexes, and tone marks).
bool noc_ocr_rectify_and_enhance_luma(
    const uint8_t* srcPixels,
    int32_t srcWidth,
    int32_t srcHeight,
    int32_t srcRowBytes,
    bool isBGRA,
    const float* quadXY8,
    uint8_t* dstLuma,
    int32_t dstWidth,
    int32_t dstHeight,
    bool* outInverted
);

// Fast zero-heap C++20 text-stroke likelihood pre-screen on a local grayscale patch (< 0.25ms).
bool noc_ocr_estimate_text_likelihood_luma(
    const uint8_t* luma,
    int32_t width,
    int32_t height,
    int32_t rowBytes,
    float* outScore
);

// Exact C++20 ARM64 NEON Bahdanau-Attention GRU greedy decoder for VietOCR vgg_seq2seq.
// Runs in < 1.5ms per text line with zero CoreML per-token dispatch overhead and zero per-step heap allocs.
// `decoderBlob` points to the verified `VietOCRDecoder.bin` (32-byte header + FP16 weight tensors).
bool noc_vietocr_decode_greedy(
    const uint8_t* decoderBlob,
    int32_t decoderBlobBytes,
    const float* encoderOutputs,
    int32_t srcLen,
    const float* initHidden,
    int32_t maxSteps,
    int32_t* outTokens,
    int32_t* outTokenCount,
    float* outMeanConfidence
);

#ifdef __cplusplus
}
#endif

#endif // NATIVE_OPTICS_CORE_H
