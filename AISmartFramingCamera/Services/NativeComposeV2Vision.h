//
//  NativeComposeV2Vision.h
//  AISmartFramingCamera
//
//  C++20 Computational Photography Scene & Aesthetic Geometry Lab for AI Compose 2.
//  Provides real, sub-10ms structural & perceptual analysis with zero extra CoreML weight:
//    - CIE L*a*b* perceptual color, directional lighting & figure-ground Delta-E contrast
//    - Connected Line Segment Extractor (Scharr + region-growing PCA) eliminating pixel-texture noise
//    - Pairwise Consensus Vanishing Point & Semantic Sky/Ground Horizon Solver
//    - Arnheim Perceptual Visual Weight & Border Distraction Heat-Map
//    - 6-Channel Summed-Area Table (Integral Image) for O(1) evaluation of 200+ candidate crops
//    - Sub-millisecond live viewfinder frame aesthetic telemetry (0..100 Live Composition Meter)
//

#ifndef NATIVE_COMPOSE_V2_VISION_H
#define NATIVE_COMPOSE_V2_VISION_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    // True connected line-segment orientation shares (noise-filtered!)
    float horizontalLineEnergy;
    float verticalLineEnergy;
    float diagonalBackslashEnergy;   // `\`
    float diagonalSlashEnergy;       // `/`
    int32_t detectedSegmentCount;
    int32_t strongDiagonalCount;

    // Horizon & Perspective Vanishing Point
    float dominantHorizonY;          // -1.0f if no reliable horizon
    float horizonConfidence;
    float vanishingPointX;           // -1.0f if none
    float vanishingPointY;
    float convergingStrength;
    float radialStrength;

    // Structural & Depth Signals
    float symmetryScore;
    float frameInFrameScore;
    float sCurveScore;
    float depthSeparation;

    // Open Breathing Space & Border Clutter
    float openSpaceLeft;
    float openSpaceRight;
    float openSpaceTop;
    float openSpaceBottom;
    float borderClutterScore;

    // CIE L*a*b* Lighting, Exposure & Perceptual Aesthetics
    float meanLuminance;             // 0..1
    float dynamicRangeContrast;      // 0..1
    float colorVibrance;             // 0..1
    float warmCoolBalance;           // -1 (cool) .. +1 (warm)
    float lightDirectionX;           // -1 (lit from left) .. +1 (lit from right)
    float lightDirectionY;           // -1 (lit from top) .. +1 (lit from bottom)
    float lightingDramaticScore;     // 0..1 (high = directional/side/rim light)
    float figureGroundDeltaE;        // 0..1 normalized subject-vs-background Lab contrast
    float visualCenterOfMassX;       // 0..1 Arnheim perceptual mass X
    float visualCenterOfMassY;       // 0..1 Arnheim perceptual mass Y
    float visualBalanceScore;        // 0..1
    float highlightClipRatio;        // 0..1
    float shadowCrushRatio;          // 0..1
} NCV2SceneAnalysis;

typedef struct {
    float cropX;
    float cropY;
    float cropW;
    float cropH;
} NCV2CropQuery;

typedef struct {
    float borderCleanliness;         // 0..1 (1 = spotless clean frame borders, 0 = bright/busy edge distractions)
    float figureGroundPop;           // 0..1 (subject contrast & depth pop inside this crop)
    float visualBalance;             // 0..1 (Arnheim left-right & top-bottom weight equilibrium)
    float breathingRoom;             // 0..1 (open negative space surrounding hero)
    float lightingCoherence;         // 0..1 (preserves favorable illumination without edge blowouts)
    float overallOpticalScore;       // 0..1 fused optical aesthetic score
} NCV2CropScore;

typedef struct {
    float borderCleanliness;         // 0..1
    float visualBalance;             // 0..1
    float exposureQuality;           // 0..1
    float sharpnessScore;            // 0..1
    float liveAestheticScore;        // 0..1 combined real-time frame aesthetic quality
} NCV2LiveFrameMetrics;

void* ncv2_vision_create(void);
void ncv2_vision_destroy(void* handle);

/// Analyzes an upright RGB24 image (typically 192–256px on longest side) plus optional `depthGrid`
/// (`depthSide x depthSide` normalized disparity floats in `[0, 1]`, nullable) and optional hero rect.
/// Also builds internal 6-channel Summed-Area Tables for subsequent O(1) `ncv2_vision_score_crops` queries.
NCV2SceneAnalysis ncv2_vision_analyze_scene(
    void* handle,
    const uint8_t* rgb24,
    int32_t width,
    int32_t height,
    const float* depthGrid,
    int32_t depthSide,
    bool hasSubjectRect,
    float subjX,
    float subjY,
    float subjW,
    float subjH
);

/// Evaluates `count` candidate crop windows in O(1) per crop using precomputed 6-channel integral images.
/// Must be called after `ncv2_vision_analyze_scene` on the same handle.
void ncv2_vision_score_crops(
    void* handle,
    bool hasSubjectRect,
    float subjX,
    float subjY,
    float subjW,
    float subjH,
    const NCV2CropQuery* queries,
    NCV2CropScore* outScores,
    int32_t count
);

/// Ultra-fast (< 0.35ms) live frame aesthetic quality telemetry on 160x213 RGB24 viewfinder frames.
NCV2LiveFrameMetrics ncv2_vision_live_frame_metrics(
    const uint8_t* rgb24,
    int32_t width,
    int32_t height,
    bool hasSubjectRect,
    float subjX,
    float subjY,
    float subjW,
    float subjH
);

#ifdef __cplusplus
}
#endif

#endif // NATIVE_COMPOSE_V2_VISION_H
