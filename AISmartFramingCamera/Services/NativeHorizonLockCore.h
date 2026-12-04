//
//  NativeHorizonLockCore.h
//  AISmartFramingCamera
//
//  C++20 360-Degree Quaternion Horizon Lock & Exact Zero-Black-Border Inscribed Crop Engine.
//  Inspired by Samsung Galaxy S26 Ultra Super Steady Horizontal Lock:
//    - 200Hz 3D Quaternion gravity projection (zero gimbal lock across unlimited 360-degree spins)
//    - Gyroscope angular-velocity phase-lead prediction (~16ms) eliminating wrist-shake lag
//    - Zenith / Nadir overhead freeze guard preventing erratic spinning when pointing straight up/down
//    - High-pass 2D Micro-EIS (pitch/yaw tremor suppression) bounded strictly inside safe margins
//    - Mathematically exact 4-corner inscribed crop solver guaranteeing ZERO black pixels at 0..360 deg
//

#ifndef NATIVE_HORIZON_LOCK_CORE_H
#define NATIVE_HORIZON_LOCK_CORE_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    float rollRadians;        // Stabilized counter-roll angle [-pi, +pi]
    float zoomScale;          // Exact zero-black inscribed crop zoom scale (>= 1.0)
    float shakeNormX;         // Bounded 2D micro-EIS horizontal offset (fraction of dstW)
    float shakeNormY;         // Bounded 2D micro-EIS vertical offset (fraction of dstH)
    float rollDegreesDisplay; // Continuous roll angle in degrees for HUD indicator
    int32_t isOverheadFrozen; // 1 when zenith/nadir overhead guard is holding roll steady
} NHLCTransformOutput;

void* nhlc_create(void);
void nhlc_destroy(void* handle);
void nhlc_reset(void* handle);

/// Feeds a 200Hz CoreMotion `deviceToWorld` unit quaternion sample into the C++20 fusion filter.
void nhlc_push_quaternion(
    void* handle,
    double qw,
    double qx,
    double qy,
    double qz,
    double timestampSec
);

/// Computes exact zero-black-pixel Metal/Lanczos transform parameters for any source/destination aspect.
/// When `constantCircle360` is true (Ultra-Wide 0.5x active), holds a breathing-free 360-degree
/// constant inscribed zoom scale so full 360-degree rotations show zero zoom pumping and zero black corners.
NHLCTransformOutput nhlc_compute_transform(
    void* handle,
    float srcW,
    float srcH,
    float dstW,
    float dstH,
    bool isVideoAspectFit,
    bool constantCircle360
);

/// Pure geometric helper: exact minimum inscribed zoom scale guaranteeing all 4 destination corners
/// map strictly inside `[margin, 1 - margin]^2` of the source frame.
float nhlc_exact_inscribed_zoom(
    float srcW,
    float srcH,
    float dstW,
    float dstH,
    bool isVideoAspectFit,
    float rollRadians,
    float shakeNormX,
    float shakeNormY,
    float uvMargin
);

/// Pure geometric helper: worst-case inscribed zoom across ALL angles [0, 2*pi) for breathing-free 360 lock.
float nhlc_constant_360_zoom(
    float srcW,
    float srcH,
    float dstW,
    float dstH,
    bool isVideoAspectFit,
    float maxShakeNorm,
    float uvMargin
);

#ifdef __cplusplus
}
#endif

#endif // NATIVE_HORIZON_LOCK_CORE_H
