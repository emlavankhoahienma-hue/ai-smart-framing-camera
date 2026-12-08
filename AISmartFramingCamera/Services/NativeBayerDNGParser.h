//
//  NativeBayerDNGParser.h
//  AISmartFramingCamera
//
//  Zero-dependency C++20 TIFF/DNG IFD + SubIFD + OpcodeList2 GainMap Parser
//  and 16-bit Linear DNG Writer for Direct RAW Computational Photography.
//

#ifndef NATIVE_BAYER_DNG_PARSER_H
#define NATIVE_BAYER_DNG_PARSER_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

// Canonical Bayer 2x2 CFA phase encoding matching Metal shader `bayerPhase`:
//   0 = RGGB: (0,0)=R, (1,0)=G, (0,1)=G, (1,1)=B
//   1 = GRBG: (0,0)=G, (1,0)=R, (0,1)=B, (1,1)=G
//   2 = GBRG: (0,0)=G, (1,0)=B, (0,1)=R, (1,1)=G
//   3 = BGGR: (0,0)=B, (1,0)=G, (0,1)=G, (1,1)=R
typedef enum NBRBayerPhase : int32_t {
    NBR_BAYER_RGGB = 0,
    NBR_BAYER_GRBG = 1,
    NBR_BAYER_GBRG = 2,
    NBR_BAYER_BGGR = 3,
    NBR_BAYER_UNKNOWN = -1
} NBRBayerPhase;

// Parsed DNG calibration & sensor metadata extracted from Apple's DNG container.
typedef struct NBRDNGMetadata {
    int32_t valid;
    int32_t bayerPhase;                // NBRBayerPhase (0..3, or -1 if absent)
    int32_t orientation;               // TIFF EXIF Orientation 1..8
    int32_t bitsPerSample;             // e.g. 10, 12, 14, 16
    int32_t rawWidth;
    int32_t rawHeight;
    int32_t activeAreaTop;
    int32_t activeAreaLeft;
    int32_t activeAreaBottom;
    int32_t activeAreaRight;

    float blackLevel[4];               // Ordered in 2x2 Bayer cell order: (0,0), (1,0), (0,1), (1,1)
    float whiteLevel;                  // e.g. 16383.0f or 4095.0f
    float baselineExposure;            // DNG BaselineExposure EV offset

    int32_t illuminant1;               // TIFF DNG CalibrationIlluminant1 (e.g. 17=StdA, 21=D65)
    int32_t illuminant2;               // TIFF DNG CalibrationIlluminant2
    int32_t hasColorMatrix1;
    int32_t hasColorMatrix2;
    int32_t hasForwardMatrix1;
    int32_t hasForwardMatrix2;
    float colorMatrix1[9];             // Row-major 3x3 XYZ->Camera
    float colorMatrix2[9];             // Row-major 3x3 XYZ->Camera
    float forwardMatrix1[9];           // Row-major 3x3 CameraWB->XYZ_D50
    float forwardMatrix2[9];           // Row-major 3x3 CameraWB->XYZ_D50

    int32_t hasAsShotNeutral;
    float asShotNeutral[3];            // Camera neutral [R, G, B]

    int32_t hasNoiseProfile;
    double noiseProfileS[3];           // Shot noise scale S per channel (or replicated from 1 pair)
    double noiseProfileO[3];           // Read noise variance O per channel

    int32_t hasGainMap;                // 1 if OpcodeList2 GainMap was parsed into `outGainMapRGBA32F`
    int32_t gainMapWidth;              // Resampled grid width (up to 64)
    int32_t gainMapHeight;             // Resampled grid height (up to 48)
} NBRDNGMetadata;

// Parse an Adobe DNG TIFF buffer in memory.
// If `outGainMapRGBA32F != NULL` and `gainMapW > 0 && gainMapH > 0`, resamples all 4 Bayer
// OpcodeList2 GainMaps into `outGainMapRGBA32F` (size `gainMapW * gainMapH * 4` floats),
// ordered as `(gain_00, gain_10, gain_01, gain_11)` matching the 2x2 Bayer cell phases!
int32_t nbr_parse_dng_metadata(
    const uint8_t* dngBytes,
    int64_t byteLength,
    NBRDNGMetadata* outMeta,
    float* outGainMapRGBA32F,
    int32_t gainMapW,
    int32_t gainMapH
);

// Write a standards-compliant 16-bit uncompressed Linear RGB DNG (PhotometricInterpretation = 34892)
// carrying the merged high-SNR linear camera RGB image and calibration tags.
// Pass `outBuffer == NULL` to query the exact required byte size.
// Returns total written byte count (or 0 on failure).
int64_t nbr_write_linear_rgb_dng(
    const uint16_t* linearRGB16Interleaved, // width * height * 3 uint16 in [0..65535]
    int32_t width,
    int32_t height,
    const NBRDNGMetadata* calibrationMeta,
    float isoValue,
    double exposureTimeSeconds,
    uint8_t* outBuffer,
    int64_t outBufferCapacity
);

#ifdef __cplusplus
}
#endif

#endif // NATIVE_BAYER_DNG_PARSER_H
