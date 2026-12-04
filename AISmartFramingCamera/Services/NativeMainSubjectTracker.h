//
//  NativeMainSubjectTracker.h
//  AISmartFramingCamera
//
//  Ultra-lightweight C++20 Gyro-Predicted Pyramidal ZNCC Main Subject Tracker (< 1ms/frame).
//  Zero CoreML, zero GPU shaders, zero per-frame heap allocations.
//

#ifndef NATIVE_MAIN_SUBJECT_TRACKER_H
#define NATIVE_MAIN_SUBJECT_TRACKER_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum : int32_t {
    NMST_STATE_IDLE = 0,
    NMST_STATE_LOCKED = 1,
    NMST_STATE_OCCLUDED_COAST = 2,
    NMST_STATE_REACQUIRED = 3,
    NMST_STATE_LOST = 4
} NMSTTrackState;

typedef struct {
    float cx;          // Upright normalized top-left center X [0, 1]
    float cy;          // Upright normalized top-left center Y [0, 1]
    float w;           // Upright normalized width [0.04, 0.96]
    float h;           // Upright normalized height [0.04, 0.96]
    float confidence;  // ZNCC confidence [0, 1]
    int32_t state;     // NMSTTrackState
} NMSTTrackResult;

void* nmst_create(void);
void nmst_destroy(void* handle);

/// Fast stride-based Y-plane downsample from full camera NV12 plane 0 (zero allocation).
void nmst_downsample_y_plane(
    const uint8_t* srcY,
    int32_t srcW,
    int32_t srcH,
    int32_t srcRowBytes,
    uint8_t* dstY,
    int32_t dstW,
    int32_t dstH
);

/// Fast stride-based BGRA -> Y luma downsample fallback.
void nmst_downsample_bgra_to_y(
    const uint8_t* srcBGRA,
    int32_t srcW,
    int32_t srcH,
    int32_t srcRowBytes,
    uint8_t* dstY,
    int32_t dstW,
    int32_t dstH
);

/// Initializes the anchor & adaptive ZNCC templates on normalized upright rect (cx, cy, w, h).
bool nmst_init_target(
    void* handle,
    const uint8_t* luma,
    int32_t width,
    int32_t height,
    float cx,
    float cy,
    float w,
    float h,
    double timestampSec
);

/// 60–120Hz zero-latency SO(3) gyroscope rotation prediction using relative device-to-world quaternions.
NMSTTrackResult nmst_predict_gyro(
    void* handle,
    double prevQw, double prevQx, double prevQy, double prevQz,
    double currQw, double currQx, double currQy, double currQz,
    float fovVerticalDeg,
    float aspectWidthOverHeight,
    float zoomRatio,
    double timestampSec
);

/// Visual pyramidal ZNCC correction + scale refinement + occlusion coast / re-acquire (< 0.8ms).
NMSTTrackResult nmst_update_visual(
    void* handle,
    const uint8_t* luma,
    int32_t width,
    int32_t height,
    float zoomRatio,
    double timestampSec
);

/// Gently re-anchors the box when a high-confidence semantic detector agrees during coast/drift.
void nmst_assist_reanchor(
    void* handle,
    const uint8_t* luma,
    int32_t width,
    int32_t height,
    float cx,
    float cy,
    float w,
    float h
);

#ifdef __cplusplus
}
#endif

#endif // NATIVE_MAIN_SUBJECT_TRACKER_H
