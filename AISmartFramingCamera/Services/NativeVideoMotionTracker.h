#ifndef NATIVE_VIDEO_MOTION_TRACKER_H
#define NATIVE_VIDEO_MOTION_TRACKER_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

// Spatial 3x3 grid x 12 YCbCr/Edge features = 108 L2-normalized floats per detection.
#define NVMT_DESC_DIM 108

// Track states emitted by the bidirectional BoT-SORT / ByteTrack associator.
#define NVMT_STATE_LOCKED         0
#define NVMT_STATE_OCCLUDED_COAST 1
#define NVMT_STATE_REACQUIRED     2
#define NVMT_STATE_LOST_HOLD      3

// Smoothness presets for the unified L1 Optimal Camera Path solver (Grundmann et al., CVPR 2011).
#define NVMT_SMOOTH_CINEMA 0
#define NVMT_SMOOTH_TIGHT  1

typedef struct NVMTDetection {
    float cx;          // Upright normalized center X in [0, 1] (top-left origin)
    float cy;          // Upright normalized center Y in [0, 1] (top-left origin)
    float w;           // Upright normalized box width in (0, 1]
    float h;           // Upright normalized box height in (0, 1]
    float headY;       // Upright normalized top-of-head/face Y in [0, 1], or < 0 if unknown
    float confidence;  // Detector confidence in [0, 1]
    int32_t categoryId;// 0=custom/other, 1=person, 2=animal, 3=vehicle, 4=ball/object
    int32_t reserved;  // 8-byte alignment padding
} NVMTDetection;

typedef struct NVMTAnchor {
    int32_t frameIdx;  // Frame index in [0, numFrames - 1]
    int32_t detIdx;    // Local detection index within that frame, or -1 if custom box
    float cx;
    float cy;
    float w;
    float h;
    float headY;
    int32_t categoryId;
} NVMTAnchor;

typedef struct NVMTTrackSample {
    double timestamp;      // Real presentation timestamp (VFR-safe seconds)
    float cx;              // Upright normalized subject center X
    float cy;              // Upright normalized subject center Y
    float w;               // Upright normalized subject width
    float h;               // Upright normalized subject height
    float headY;           // Upright normalized head/face top Y (< 0 if unavailable)
    float confidence;      // Association/bridge confidence in [0, 1]
    int32_t state;         // NVMT_STATE_*
    int32_t matchedDetIdx; // Matched local detection index, or -1 when coasting/bridged
} NVMTTrackSample;

typedef struct NVMTTrackDiagnostics {
    int32_t lockedCount;
    int32_t occludedCount;
    int32_t lostCount;
    int32_t reacquireCount;
    int32_t idSwitchRiskCount;
} NVMTTrackDiagnostics;

typedef struct NVMTPathConfig {
    float srcWidth;                // Upright source width in pixels
    float srcHeight;               // Upright source height in pixels
    float outWidth;                // Target output width in pixels
    float outHeight;               // Target output height in pixels
    float targetSubjectHeightRatio;// Framing scale (e.g., 0.50 close, 0.36 medium, 0.24 wide)
    float minCropSrcShortPx;       // Explicit Source-Pixel Zoom Cap (e.g. 0.55 * min(srcShort, outShort))
    float headroomRatio;           // Top headroom fraction for person framing (e.g. 0.14)
    float leadRoomGain;            // Velocity look-ahead bias (e.g. 0.065)
    int32_t smoothnessMode;        // NVMT_SMOOTH_CINEMA or NVMT_SMOOTH_TIGHT
    int32_t isPersonSubject;       // 1 if subject is a person (enables headroom logic)
} NVMTPathConfig;

typedef struct NVMTCameraSample {
    double timestamp; // Real presentation timestamp (VFR-safe seconds)
    float cx;         // Clamped upright normalized camera center X
    float cy;         // Clamped upright normalized camera center Y
    float cropW;      // Clamped upright normalized crop width
    float cropH;      // Clamped upright normalized crop height
    float rawZoom;    // Relative zoom = maxCropH / cropH (>= 1.0)
    int32_t hitZoomCap; // 1 if Source-Pixel Zoom Cap limited further zoom-in
} NVMTCameraSample;

// 1. Zero-copy NV12 Plane 0 (Y) upright downsampler (ARM64 NEON + portable scalar fallback).
// orientationCode matches CGImagePropertyOrientation rawValue (1..8).
void nvmt_downsample_nv12_luma_upright(
    const uint8_t* yPlane,
    int32_t rawWidth,
    int32_t rawHeight,
    int32_t yRowBytes,
    int32_t orientationCode,
    uint8_t* dstGray,
    int32_t dstWidth,
    int32_t dstHeight
);

// 2. Zero-copy NV12 Spatial 3x3 YCbCr + Edge-Orientation Appearance Descriptor (108 floats, L2-normalized).
// Reads directly from raw NV12 Plane 0 (Y) and Plane 1 (CbCr) using upright normalized box coordinates.
bool nvmt_extract_nv12_descriptor(
    const uint8_t* yPlane,
    int32_t yRowBytes,
    const uint8_t* cbcrPlane,
    int32_t cbcrRowBytes,
    int32_t rawWidth,
    int32_t rawHeight,
    int32_t orientationCode,
    float boxMinX,
    float boxMinY,
    float boxMaxX,
    float boxMaxY,
    float* outDesc108
);

// 3. Cosine distance in [0, 2] between two L2-normalized 108-d descriptors (ARM64 NEON).
float nvmt_descriptor_cosine_distance(
    const float* descA,
    const float* descB
);

// 4. Global Camera Motion Compensation (GMC) between two consecutive upright downsampled luma frames.
// Uses 3-level Pyramidal IC-LK sparse flow + forward-backward validation + deterministic RANSAC translation.
// Outputs normalized upright background shift (outDx, outDy) and consensus inlier ratio.
void nvmt_estimate_global_motion_luma(
    const uint8_t* prevGray,
    const uint8_t* currGray,
    int32_t width,
    int32_t height,
    float* outNormDx,
    float* outNormDy,
    float* outInlierRatio
);

// 5. Bidirectional Multi-Anchor BoT-SORT / ByteTrack Association + RTS Occlusion Bridge.
// Runs entirely in-memory over cached single-pass frame detections + 108-d descriptors + GMC vectors.
bool nvmt_associate_bidirectional(
    int32_t numFrames,
    const double* timestamps,
    const float* gmcDx,
    const float* gmcDy,
    const int32_t* frameDetOffsets, // length numFrames + 1
    const NVMTDetection* detections,
    const float* detDescriptors,    // length totalDets * NVMT_DESC_DIM (nullable)
    int32_t numAnchors,
    const NVMTAnchor* anchors,
    const float* anchorDescriptors, // length numAnchors * NVMT_DESC_DIM (nullable)
    NVMTTrackSample* outTrack,      // length numFrames
    NVMTTrackDiagnostics* outDiagnostics
);

// 6. Unified L1 Optimal Camera Path Solver (Grundmann et al., CVPR 2011) via Banded Cholesky IRLS.
// Jointly produces tripod lock (D1), constant-velocity pan (D2), smooth ease (D3), and piecewise-constant zoom
// with Headroom, Lead Room, and explicit Source-Pixel Zoom Cap.
bool nvmt_solve_l1_camera_path(
    int32_t numFrames,
    const NVMTTrackSample* track,
    const NVMTPathConfig* config,
    NVMTCameraSample* outPath, // length numFrames
    int32_t* outHitZoomCapAny
);

// 7. Monotone Cubic Hermite (Fritsch-Carlson PCHIP) VFR Evaluator with Post-Interpolation [0, 1] Hard Clamp.
// Mathematically guaranteed zero overshoot and zero black borders at any presentation timestamp.
void nvmt_evaluate_camera_path_pchip(
    int32_t numFrames,
    const NVMTCameraSample* path,
    double queryTimestamp,
    float srcAspect,
    float outAspect,
    float* outCx,
    float* outCy,
    float* outCropW,
    float* outCropH
);

// 8. Bidirectional Multi-Scale ZNCC Visual Patch Tracker over compact upright luma frames.
// Tracks ANY arbitrary visual object (non-COCO toys, cups, pets, blurred dancers) both backward
// (anchor -> 0) and forward (anchor -> numFrames - 1) using GMC prediction, 3-scale coarse-to-fine ZNCC,
// Peak-to-Sidelobe Ratio (PSR) occlusion gating, sub-pixel refinement, and 55/45 anchor/online template bank.
bool nvmt_track_visual_patch_bidirectional(
    int32_t numFrames,
    const uint8_t* lumaFramesFlat, // length numFrames * width * height
    int32_t width,
    int32_t height,
    const float* gmcDx,            // length numFrames (nullable)
    const float* gmcDy,            // length numFrames (nullable)
    int32_t anchorFrameIdx,
    float anchorCx,
    float anchorCy,
    float anchorW,
    float anchorH,
    int32_t categoryId,
    NVMTDetection* outVisualDets   // length numFrames; confidence == 0 indicates occluded/lost
);

#ifdef __cplusplus
}
#endif

#endif // NATIVE_VIDEO_MOTION_TRACKER_H
