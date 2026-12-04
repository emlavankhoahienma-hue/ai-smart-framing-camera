//
//  NativeComposeV2Director.h
//  AISmartFramingCamera
//
//  C++20 3D World-Locked Optical Director & Multi-Cue Visual Fusion Engine for AI Compose 2.
//  Solves target runaway / drift completely by anchoring the AI composition aim point on the
//  3D unit sphere S^2 using exact iPhone pinhole intrinsics + 200Hz SLERP pose ring buffer +
//  4-state Tangent-Plane ESKF (Joseph SPD) + Triple-Gated (ZNCC + PSR + Color/HOG) visual verifier.
//

#ifndef NATIVE_COMPOSE_V2_DIRECTOR_H
#define NATIVE_COMPOSE_V2_DIRECTOR_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    NCV2_ALIGN_IDLE = 0,
    NCV2_ALIGN_OFFSCREEN = 1,
    NCV2_ALIGN_APPROACHING = 2,
    NCV2_ALIGN_FINE_TUNING = 3,
    NCV2_ALIGN_LOCKED = 4,
    NCV2_ALIGN_READY = 5
} NCV2AlignPhase;

typedef struct {
    // World-locked 3D aim point projected into normalized upright [0, 1] buffer space
    float rawAimX;
    float rawAimY;
    // Tremor-filtered + C2 magnetic-cushioned aim point in normalized [0, 1] space
    float filteredAimX;
    float filteredAimY;
    // Projected live subject focal point & bounding box in normalized [0, 1] space
    float subjectAnchorX;
    float subjectAnchorY;
    float subjectBoxX;
    float subjectBoxY;
    float subjectBoxW;
    float subjectBoxH;
    // Direction vector & angular error from optical center (0.5, 0.5) to world-locked aim point
    float aimErrorNorm;        // Euclidean normalized distance from (0.5, 0.5)
    float aimErrorDegrees;     // True 3D angular separation in degrees
    float cameraAngularSpeedDegPerSec;
    float outwardSpeedNormPerSec;
    // Visual verification quality metrics
    float visualConfidence;    // 0..1 fused ZNCC + Color + HOG confidence
    float visualPSR;           // Peak-to-Sidelobe Ratio (unimodality quality)
    float colorSimilarity;     // Bhattacharyya color histogram score
    float alignedHoldSec;      // Continuous time spent locked & steady
    float alignmentScore;      // Smooth 0..1 alignment score
    int32_t isAimInFront;      // 1 if 3D aim ray is in front of camera
    int32_t isAimOnScreen;     // 1 if projected aim point is inside [0, 1]^2
    int32_t isVisualVerified;  // 1 if last visual check passed triple anti-hijack gate
    int32_t alignPhase;        // NCV2AlignPhase
} NCV2DirectorState;

typedef struct {
    double fovLongDegrees;
    double aspectWidthOverHeight;
    double displayZoom;
    double cx;
    double cy;
} NCV2OpticsCalibration;

void* ncv2_director_create(void);
void ncv2_director_destroy(void* handle);
void ncv2_director_reset(void* handle);

/// Pushes a 200Hz CoreMotion `deviceToWorld` unit quaternion into the 5-second SLERP pose ring buffer.
/// Also updates real-time angular velocity and tremor diagnostics.
void ncv2_director_push_pose(
    void* handle,
    double qw,
    double qx,
    double qy,
    double qz,
    double timestampSec
);

/// Updates live camera optical calibration (exact match to `CompositionPureCalculations.calculateIntrinsics`).
void ncv2_director_set_optics(
    void* handle,
    double fovLongDegrees,
    double aspectWidthOverHeight,
    double displayZoom
);

/// Anchors a new AI Compose 2 shot on the 3D world sphere using the exact SLERP-interpolated pose
/// at `captureTimestampSec` (so user hand movement during 0.5s–2.5s Local/Cloud analysis causes ZERO offset!).
/// - `aimX, aimY`: normalized [0, 1] ideal camera optical center aim point in the captured frame.
/// - `subjCx, subjCy, subjW, subjH`: normalized [0, 1] hero subject focal anchor & bounds in captured frame.
/// - `targetAnchorX, targetAnchorY`: normalized [0, 1] composition target position of the subject in final frame.
/// - `recommendedZoom`: target optical zoom (1.0..5.0) for this shot.
/// - `rgb160`: optional downsampled 160x213 RGB24 (3 bytes/pixel) buffer for multi-cue anti-hijack visual template.
bool ncv2_director_anchor_shot(
    void* handle,
    double captureTimestampSec,
    NCV2OpticsCalibration captureOptics,
    float aimX,
    float aimY,
    float subjAnchorX,
    float subjAnchorY,
    float subjBoxX,
    float subjBoxY,
    float subjBoxW,
    float subjBoxH,
    float targetAnchorX,
    float targetAnchorY,
    float recommendedZoom,
    const uint8_t* rgb160,
    int32_t imgW,
    int32_t imgH
);

/// Updates the active shot's target geometry (e.g. when user switches between Shot 1 / Shot 2 / Shot 3
/// in the bottom Director Dock) WITHOUT losing the locked 3D subject world ray or pose history!
bool ncv2_director_switch_plan(
    void* handle,
    double captureTimestampSec,
    NCV2OpticsCalibration captureOptics,
    float aimX,
    float aimY,
    float targetAnchorX,
    float targetAnchorY,
    float recommendedZoom
);

/// Evaluates the current 120Hz projected aim target, alignment phase, and C2 magnetic well at `nowTimestampSec`.
/// Zero allocations, < 0.02ms execution time.
NCV2DirectorState ncv2_director_evaluate(
    void* handle,
    double nowTimestampSec,
    float horizonRollErrorDeg,
    bool horizonSensitive
);

/// Runs fast (< 1.1ms) multi-cue visual verification (Pyramidal ZNCC + PSR + 24-bin Color Histogram +
/// 32-dim Gradient Orientation HOG) on a 160x213 RGB24 frame and fuses verified subject motion / parallax
/// into the 4-state S^2 Tangent-Plane ESKF (rejecting background hijacks strictly).
NCV2DirectorState ncv2_director_update_visual_rgb(
    void* handle,
    const uint8_t* rgb160,
    int32_t imgW,
    int32_t imgH,
    double frameTimestampSec,
    NCV2OpticsCalibration frameOptics,
    float horizonRollErrorDeg,
    bool horizonSensitive
);

/// Optional semantic fusion from fast Apple Vision face/human/animal detection (e.g. moving portrait).
void ncv2_director_fuse_semantic_observation(
    void* handle,
    float obsAnchorX,
    float obsAnchorY,
    float obsW,
    float obsH,
    float confidence,
    double frameTimestampSec,
    NCV2OpticsCalibration frameOptics
);

/// Fast zero-allocation downsamplers to produce 160x213 RGB24 for multi-cue visual verification.
void ncv2_downsample_nv12_to_rgb(
    const uint8_t* srcY,
    int32_t yStride,
    const uint8_t* srcUV,
    int32_t uvStride,
    int32_t srcW,
    int32_t srcH,
    uint8_t* dstRGB,
    int32_t dstW,
    int32_t dstH
);

void ncv2_downsample_bgra_to_rgb(
    const uint8_t* srcBGRA,
    int32_t srcStride,
    int32_t srcW,
    int32_t srcH,
    uint8_t* dstRGB,
    int32_t dstW,
    int32_t dstH
);

#ifdef __cplusplus
}
#endif

#endif // NATIVE_COMPOSE_V2_DIRECTOR_H
