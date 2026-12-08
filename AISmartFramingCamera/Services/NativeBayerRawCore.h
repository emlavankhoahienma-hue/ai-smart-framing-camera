//
//  NativeBayerRawCore.h
//  AISmartFramingCamera
//
//  C++20 + ARM64 NEON Computational Photography Core for Direct RAW:
//  - Green-channel Bayer Tenengrad sharpness & exposure telemetry
//  - Adobe DNG 1.6 CCT solver, Bradford chromatic adaptation & Camera->Linear Display P3 CCM
//  - Huber-IRLS global affine camera motion regularization + spatial median repair
//  - Fritsch-Carlson monotonic cubic Hermite 256-entry Tone Curve LUT builder
//  - Adobe .cube 3D LUT parser
//

#ifndef NATIVE_BAYER_RAW_CORE_H
#define NATIVE_BAYER_RAW_CORE_H

#include "NativeBayerDNGParser.h"
#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

// Exact 16-byte struct matching Metal's `DRTileMotionVector`
typedef struct NBRTileMotionVector {
    float dx;
    float dy;
    float sadError;
    uint32_t isInvalid;
} NBRTileMotionVector;

typedef struct NBRBayerFrameStats {
    float sharpnessScore;      // Center-weighted Bayer green-channel Tenengrad acutance
    float meanNormalizedLuma;  // Normalized mean green signal in [0..1]
    float highlightClipRatio;  // Fraction of pixels near saturation (>= 98.5% whiteLevel)
    float shadowRatio;         // Fraction of pixels in deep shadow (< 3% whiteLevel)
    uint32_t rawMin;           // Minimum raw uint16 sample observed in CVPixelBuffer
    uint32_t rawP01;           // 1st percentile raw uint16 sample (tracks shifted BlackLevel)
    uint32_t rawP50;           // Median raw uint16 sample
    uint32_t rawP98;           // 98th percentile raw uint16 sample
    uint32_t rawMax;           // Maximum raw uint16 sample
    float low2BitsZeroRatio;   // Fraction of samples with (raw & 0x3) == 0 (detects 14-bit MSB << 2)
    float low4BitsZeroRatio;   // Fraction of samples with (raw & 0xF) == 0 (detects 12-bit MSB << 4)
} NBRBayerFrameStats;

typedef struct NBRRawBitAlignment {
    int32_t rightShift;          // 0, 2, 4, or 6 bits to align CVPixelBuffer uint16 to DNG WhiteLevel
    float effectiveWhiteLevel;   // WhiteLevel guaranteed >= shifted rawMax
    float linearP50;             // Calibrated linear median in [0..1] after shift & black/white norm
    float linearP98;             // Calibrated linear 98th percentile in [0..1]
} NBRRawBitAlignment;

typedef struct NBRColorScienceResult {
    float wbMultipliers[3];    // [R, G, B] applied to linear sensor RGB (normalized so min == 1.0 for clean highlight headroom!)
    float camToDisplayP3[9];   // Row-major 3x3 matrix mapping white-balanced linear camera RGB -> Linear Display P3
    float estimatedCCT;        // Solved Correlated Color Temperature in Kelvin (before user shift)
    float finalCCT;            // Final CCT after XML wbTemperatureShift
    float exposureGain;        // Combined linear gain from DNG BaselineExposure + XML boost
    float sensorNoiseShot;     // Calibrated linear-domain Shot noise variance slope S
    float sensorNoiseRead;     // Calibrated linear-domain Read noise variance floor O
} NBRColorScienceResult;

typedef struct NBRMotionFieldSummary {
    float validTileRatio;
    float meanSAD;
    float globalShiftX;
    float globalShiftY;
    int32_t isReliable;
} NBRMotionFieldSummary;

// Evaluate Bayer RAW 16-bit frame sharpness & exposure metrics directly on locked CVPixelBuffer memory.
void nbr_score_bayer_frame_u16(
    const uint16_t* rawBase,
    int32_t width,
    int32_t height,
    int32_t rowBytes,
    int32_t bayerPhase,
    float blackLevelMean,
    float whiteLevel,
    NBRBayerFrameStats* outStats
);

// Detect MSB/LSB bit alignment between raw uint16 CVPixelBuffer samples and DNG BlackLevel/WhiteLevel
// (prevents 4x/16x white-out when Apple CoreVideo delivers 14-bit/12-bit Bayer MSB-shifted in uint16).
void nbr_detect_raw_bit_alignment(
    const NBRBayerFrameStats* stats,
    float blackLevelMean,
    float dngWhiteLevel,
    NBRRawBitAlignment* outAlignment
);

// Solve Adobe DNG 1.6 white balance, CCT, Bradford chromatic adaptation, Camera->Linear Display P3 matrix,
// and sensor Shot+Read noise model scaled by XML Config.
void nbr_compute_color_science(
    const NBRDNGMetadata* meta,
    float capturedISO,
    float wbTempShiftKelvin,
    float wbTintShift,
    float redGain,
    float greenGain,
    float blueGain,
    float noiseAlphaScale,
    float noiseBetaScale,
    NBRColorScienceResult* outColor
);

// Regularize Metal Level-0 CFA tile motion field in-place using 5-iteration Huber-IRLS global affine fit
// + 3x3 spatial median outlier repair.
void nbr_regularize_bayer_motion_field(
    NBRTileMotionVector* tileVectors,
    int32_t numTilesX,
    int32_t numTilesY,
    float ghostStrictness,
    NBRMotionFieldSummary* outSummary
);

// Build a strictly monotonic 256-entry Tone Curve LUT using Fritsch-Carlson cubic Hermite interpolation.
void nbr_build_tone_curve_lut256(
    float blackPoint,
    float midtoneGamma,
    float curveShadows,
    float curveDarks,
    float curveMidtones,
    float curveLights,
    float curveHighlights,
    float* outLUT256
);

// Parse an Adobe .cube 3D LUT text buffer.
// Pass `outRGBA32F == NULL` to query the parsed cube dimension `outCubeSize` (e.g. 33).
// Returns 1 on success, 0 on failure.
int32_t nbr_parse_cube_lut(
    const uint8_t* cubeBytes,
    int64_t byteLength,
    int32_t* outCubeSize,
    float* outRGBA32F,
    int64_t outFloatCapacity
);

#ifdef __cplusplus
}
#endif

#endif // NATIVE_BAYER_RAW_CORE_H
