//
//  NativeBayerDNGParser.cpp
//  AISmartFramingCamera
//
//  Standards-compliant, bounds-checked C++20 TIFF/DNG IFD + SubIFD + OpcodeList2 GainMap Parser
//  and 16-bit Linear RGB DNG Writer (zero external dependencies, hardened against malformed inputs).
//

#include "NativeBayerDNGParser.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <vector>

namespace {

struct ByteReader {
    const uint8_t* data;
    size_t size;
    bool littleEndian;

    bool inRange(size_t offset, size_t len) const {
        return offset <= size && len <= (size - offset);
    }

    uint16_t readU16(size_t offset) const {
        if (!inRange(offset, 2)) return 0;
        if (littleEndian) {
            return static_cast<uint16_t>(data[offset]) |
                   (static_cast<uint16_t>(data[offset + 1]) << 8);
        }
        return (static_cast<uint16_t>(data[offset]) << 8) |
               static_cast<uint16_t>(data[offset + 1]);
    }

    uint32_t readU32(size_t offset) const {
        if (!inRange(offset, 4)) return 0;
        if (littleEndian) {
            return static_cast<uint32_t>(data[offset]) |
                   (static_cast<uint32_t>(data[offset + 1]) << 8) |
                   (static_cast<uint32_t>(data[offset + 2]) << 16) |
                   (static_cast<uint32_t>(data[offset + 3]) << 24);
        }
        return (static_cast<uint32_t>(data[offset]) << 24) |
               (static_cast<uint32_t>(data[offset + 1]) << 16) |
               (static_cast<uint32_t>(data[offset + 2]) << 8) |
               static_cast<uint32_t>(data[offset + 3]);
    }

    int32_t readS32(size_t offset) const {
        return static_cast<int32_t>(readU32(offset));
    }

    uint64_t readU64(size_t offset) const {
        if (!inRange(offset, 8)) return 0;
        if (littleEndian) {
            uint64_t lo = readU32(offset);
            uint64_t hi = readU32(offset + 4);
            return lo | (hi << 32);
        }
        uint64_t hi = readU32(offset);
        uint64_t lo = readU32(offset + 4);
        return (hi << 32) | lo;
    }

    float readF32(size_t offset) const {
        uint32_t bits = readU32(offset);
        float out = 0.0f;
        std::memcpy(&out, &bits, sizeof(float));
        return out;
    }

    double readF64(size_t offset) const {
        uint64_t bits = readU64(offset);
        double out = 0.0;
        std::memcpy(&out, &bits, sizeof(double));
        return out;
    }

    // Big-endian readers specifically required by Adobe DNG OpcodeList specification!
    uint32_t readU32BE(size_t offset) const {
        if (!inRange(offset, 4)) return 0;
        return (static_cast<uint32_t>(data[offset]) << 24) |
               (static_cast<uint32_t>(data[offset + 1]) << 16) |
               (static_cast<uint32_t>(data[offset + 2]) << 8) |
               static_cast<uint32_t>(data[offset + 3]);
    }

    float readF32BE(size_t offset) const {
        uint32_t bits = readU32BE(offset);
        float out = 0.0f;
        std::memcpy(&out, &bits, sizeof(float));
        return out;
    }

    double readF64BE(size_t offset) const {
        if (!inRange(offset, 8)) return 0.0;
        uint64_t hi = readU32BE(offset);
        uint64_t lo = readU32BE(offset + 4);
        uint64_t bits = (hi << 32) | lo;
        double out = 0.0;
        std::memcpy(&out, &bits, sizeof(double));
        return out;
    }
};

static size_t tiffTypeSize(uint16_t type) {
    switch (type) {
        case 1:  // BYTE
        case 2:  // ASCII
        case 6:  // SBYTE
        case 7:  // UNDEFINED
            return 1;
        case 3:  // SHORT
        case 8:  // SSHORT
            return 2;
        case 4:  // LONG
        case 9:  // SLONG
        case 11: // FLOAT
        case 13: // IFD
            return 4;
        case 5:  // RATIONAL
        case 10: // SRATIONAL
        case 12: // DOUBLE
            return 8;
        default:
            return 0;
    }
}

static size_t resolveValueOffset(const ByteReader& r, size_t entryOffset, uint16_t type, uint32_t count) {
    size_t elemSize = tiffTypeSize(type);
    if (elemSize == 0 || count == 0) return size_t(-1);
    if (count > (r.size / elemSize)) return size_t(-1);
    size_t totalBytes = static_cast<size_t>(count) * elemSize;
    if (totalBytes <= 4) {
        return entryOffset + 8;
    }
    uint32_t off = r.readU32(entryOffset + 8);
    if (!r.inRange(off, totalBytes)) return size_t(-1);
    return static_cast<size_t>(off);
}

static bool readNumericValues(const ByteReader& r, size_t valOffset, uint16_t type, uint32_t count, std::vector<double>& out) {
    out.clear();
    if (valOffset == size_t(-1) || count == 0 || count > 64) return false;
    size_t elemSize = tiffTypeSize(type);
    if (elemSize == 0 || !r.inRange(valOffset, static_cast<size_t>(count) * elemSize)) return false;

    out.reserve(count);
    for (uint32_t i = 0; i < count; ++i) {
        size_t p = valOffset + static_cast<size_t>(i) * elemSize;
        double v = 0.0;
        switch (type) {
            case 1: v = static_cast<double>(r.data[p]); break;
            case 6: v = static_cast<double>(static_cast<int8_t>(r.data[p])); break;
            case 3: v = static_cast<double>(r.readU16(p)); break;
            case 8: v = static_cast<double>(static_cast<int16_t>(r.readU16(p))); break;
            case 4: v = static_cast<double>(r.readU32(p)); break;
            case 9: v = static_cast<double>(r.readS32(p)); break;
            case 5: {
                uint32_t num = r.readU32(p);
                uint32_t den = r.readU32(p + 4);
                v = (den != 0) ? (static_cast<double>(num) / static_cast<double>(den)) : 0.0;
                break;
            }
            case 10: {
                int32_t num = r.readS32(p);
                int32_t den = r.readS32(p + 4);
                v = (den != 0) ? (static_cast<double>(num) / static_cast<double>(den)) : 0.0;
                break;
            }
            case 11: v = static_cast<double>(r.readF32(p)); break;
            case 12: v = r.readF64(p); break;
            default: return false;
        }
        if (!std::isfinite(v)) v = 0.0;
        out.push_back(v);
    }
    return true;
}

static int32_t decodeCFAPattern(uint8_t c00, uint8_t c10, uint8_t c01, uint8_t c11) {
    // DNG CFA color values: 0=Red, 1=Green, 2=Blue
    if (c00 == 0 && c10 == 1 && c01 == 1 && c11 == 2) return NBR_BAYER_RGGB;
    if (c00 == 1 && c10 == 0 && c01 == 2 && c11 == 1) return NBR_BAYER_GRBG;
    if (c00 == 1 && c10 == 2 && c01 == 0 && c11 == 1) return NBR_BAYER_GBRG;
    if (c00 == 2 && c10 == 1 && c01 == 1 && c11 == 0) return NBR_BAYER_BGGR;
    return NBR_BAYER_UNKNOWN;
}

static void parseOpcodeList2GainMaps(
    const ByteReader& r,
    size_t listOffset,
    size_t listBytes,
    int32_t rawW,
    int32_t rawH,
    float* outGainMapRGBA32F,
    int32_t outW,
    int32_t outH,
    int32_t* outHasGainMap
) {
    if (!outGainMapRGBA32F || outW <= 0 || outH <= 0 || listBytes < 4 || !r.inRange(listOffset, listBytes)) {
        return;
    }
    uint32_t opcodeCount = r.readU32BE(listOffset);
    if (opcodeCount == 0 || opcodeCount > 64) return;

    size_t cursor = listOffset + 4;
    const size_t listEnd = listOffset + listBytes;

    // Initialize output gain map to 1.0 across all 4 Bayer cell positions
    const size_t totalFloats = static_cast<size_t>(outW) * static_cast<size_t>(outH) * 4;
    for (size_t i = 0; i < totalFloats; ++i) {
        outGainMapRGBA32F[i] = 1.0f;
    }

    bool anyApplied = false;
    const double imgW = std::max(1.0, static_cast<double>(rawW > 0 ? rawW : 4032));
    const double imgH = std::max(1.0, static_cast<double>(rawH > 0 ? rawH : 3024));

    for (uint32_t op = 0; op < opcodeCount; ++op) {
        if (cursor + 16 > listEnd) break;
        uint32_t opcodeID = r.readU32BE(cursor);
        // uint32_t dngVersion = r.readU32BE(cursor + 4);
        // uint32_t flags      = r.readU32BE(cursor + 8);
        uint32_t paramBytes = r.readU32BE(cursor + 12);
        cursor += 16;
        if (paramBytes > (listEnd - cursor)) break;

        // Opcode ID 9 = GainMap (Adobe DNG Spec 1.3+)
        if (opcodeID == 9 && paramBytes >= 76) {
            size_t p = cursor;
            uint32_t top       = r.readU32BE(p + 0);
            uint32_t left      = r.readU32BE(p + 4);
            uint32_t bottom    = r.readU32BE(p + 8);
            uint32_t right     = r.readU32BE(p + 12);
            // uint32_t plane  = r.readU32BE(p + 16);
            // uint32_t planes = r.readU32BE(p + 20);
            uint32_t rowPitch  = r.readU32BE(p + 24);
            uint32_t colPitch  = r.readU32BE(p + 28);
            uint32_t mapPointsV = r.readU32BE(p + 32);
            uint32_t mapPointsH = r.readU32BE(p + 36);
            double mapSpacingV = r.readF64BE(p + 40);
            double mapSpacingH = r.readF64BE(p + 48);
            double mapOriginV  = r.readF64BE(p + 56);
            double mapOriginH  = r.readF64BE(p + 64);
            uint32_t mapPlanes = r.readU32BE(p + 72);

            const size_t dataStart = p + 76;
            const uint64_t expectedSamples =
                static_cast<uint64_t>(mapPointsV) * static_cast<uint64_t>(mapPointsH) * static_cast<uint64_t>(mapPlanes);
            if (mapPointsV >= 2 && mapPointsH >= 2 && mapPointsV <= 256 && mapPointsH <= 256 &&
                mapPlanes >= 1 && mapPlanes <= 4 &&
                expectedSamples * 4ULL <= static_cast<uint64_t>(paramBytes - 76)) {

                const double areaTop    = static_cast<double>(top);
                const double areaLeft   = static_cast<double>(left);
                const double areaH      = std::max(1.0, static_cast<double>(bottom > top ? (bottom - top) : imgH));
                const double areaW      = std::max(1.0, static_cast<double>(right > left ? (right - left) : imgW));

                // Determine which 2x2 Bayer cell slot(s) this GainMap applies to:
                // (0,0) -> ch 0, (1,0) -> ch 1, (0,1) -> ch 2, (1,1) -> ch 3
                bool channelMask[4] = { false, false, false, false };
                if (rowPitch <= 1 && colPitch <= 1) {
                    channelMask[0] = channelMask[1] = channelMask[2] = channelMask[3] = true;
                } else {
                    int rx = static_cast<int>(left & 1u);
                    int ry = static_cast<int>(top & 1u);
                    channelMask[ry * 2 + rx] = true;
                }

                auto sampleGrid = [&](double uNorm, double vNorm) -> float {
                    double gx = (mapSpacingH > 1e-9)
                        ? ((uNorm - mapOriginH) / mapSpacingH)
                        : (uNorm * static_cast<double>(mapPointsH - 1));
                    double gy = (mapSpacingV > 1e-9)
                        ? ((vNorm - mapOriginV) / mapSpacingV)
                        : (vNorm * static_cast<double>(mapPointsV - 1));
                    gx = std::clamp(gx, 0.0, static_cast<double>(mapPointsH - 1));
                    gy = std::clamp(gy, 0.0, static_cast<double>(mapPointsV - 1));

                    uint32_t x0 = static_cast<uint32_t>(std::floor(gx));
                    uint32_t y0 = static_cast<uint32_t>(std::floor(gy));
                    uint32_t x1 = std::min(x0 + 1, mapPointsH - 1);
                    uint32_t y1 = std::min(y0 + 1, mapPointsV - 1);
                    float fx = static_cast<float>(gx - static_cast<double>(x0));
                    float fy = static_cast<float>(gy - static_cast<double>(y0));

                    auto fetch = [&](uint32_t x, uint32_t y) -> float {
                        size_t idx = (static_cast<size_t>(y) * mapPointsH + x) * mapPlanes;
                        float g = r.readF32BE(dataStart + idx * 4);
                        return (std::isfinite(g) && g > 0.25f && g < 6.0f) ? g : 1.0f;
                    };
                    float g00 = fetch(x0, y0);
                    float g10 = fetch(x1, y0);
                    float g01 = fetch(x0, y1);
                    float g11 = fetch(x1, y1);
                    float topRow = g00 * (1.0f - fx) + g10 * fx;
                    float botRow = g01 * (1.0f - fx) + g11 * fx;
                    return topRow * (1.0f - fy) + botRow * fy;
                };

                for (int32_t y = 0; y < outH; ++y) {
                    double py = ((static_cast<double>(y) + 0.5) / static_cast<double>(outH)) * imgH;
                    double vNorm = std::clamp((py - areaTop) / areaH, 0.0, 1.0);
                    for (int32_t x = 0; x < outW; ++x) {
                        double px = ((static_cast<double>(x) + 0.5) / static_cast<double>(outW)) * imgW;
                        double uNorm = std::clamp((px - areaLeft) / areaW, 0.0, 1.0);
                        float gainVal = sampleGrid(uNorm, vNorm);
                        size_t dstBase = (static_cast<size_t>(y) * static_cast<size_t>(outW) + static_cast<size_t>(x)) * 4;
                        for (int ch = 0; ch < 4; ++ch) {
                            if (channelMask[ch]) {
                                outGainMapRGBA32F[dstBase + ch] *= gainVal;
                            }
                        }
                    }
                }
                anyApplied = true;
            }
        }
        cursor += paramBytes;
    }

    if (anyApplied && outHasGainMap) {
        *outHasGainMap = 1;
    }
}

struct ParsedOpcodeRef {
    size_t offset = 0;
    size_t length = 0;
};

static void parseIFD(
    const ByteReader& r,
    size_t ifdOffset,
    int depth,
    NBRDNGMetadata& meta,
    ParsedOpcodeRef& opcodeList2Ref,
    std::vector<size_t>& visitedOffsets
) {
    if (depth > 4 || ifdOffset == 0 || !r.inRange(ifdOffset, 2)) return;
    for (size_t prev : visitedOffsets) {
        if (prev == ifdOffset) return; // Cycle guard against malicious TIFF
    }
    visitedOffsets.push_back(ifdOffset);

    uint16_t entryCount = r.readU16(ifdOffset);
    if (entryCount == 0 || entryCount > 512) return;
    size_t tableBytes = 2 + static_cast<size_t>(entryCount) * 12;
    if (!r.inRange(ifdOffset, tableBytes)) return;

    std::vector<double> vals;
    std::vector<size_t> subIFDs;

    bool isFullResRAWIFD = false;
    int32_t ifdWidth = 0;
    int32_t ifdHeight = 0;
    int32_t ifdBits = 0;
    int32_t ifdPhotometric = -1;

    for (uint16_t i = 0; i < entryCount; ++i) {
        size_t eOff = ifdOffset + 2 + static_cast<size_t>(i) * 12;
        uint16_t tag = r.readU16(eOff);
        uint16_t type = r.readU16(eOff + 2);
        uint32_t count = r.readU32(eOff + 4);
        size_t vOff = resolveValueOffset(r, eOff, type, count);

        switch (tag) {
            case 254: // NewSubfileType (0 = full-res image)
                if (readNumericValues(r, vOff, type, count, vals) && !vals.empty()) {
                    if (static_cast<int32_t>(vals[0]) == 0) isFullResRAWIFD = true;
                }
                break;
            case 256: // ImageWidth
                if (readNumericValues(r, vOff, type, count, vals) && !vals.empty()) {
                    ifdWidth = static_cast<int32_t>(vals[0]);
                }
                break;
            case 257: // ImageLength
                if (readNumericValues(r, vOff, type, count, vals) && !vals.empty()) {
                    ifdHeight = static_cast<int32_t>(vals[0]);
                }
                break;
            case 258: // BitsPerSample
                if (readNumericValues(r, vOff, type, count, vals) && !vals.empty()) {
                    ifdBits = static_cast<int32_t>(vals[0]);
                }
                break;
            case 262: // PhotometricInterpretation (32803 = CFA Bayer)
                if (readNumericValues(r, vOff, type, count, vals) && !vals.empty()) {
                    ifdPhotometric = static_cast<int32_t>(vals[0]);
                }
                break;
            case 274: // Orientation
                if (readNumericValues(r, vOff, type, count, vals) && !vals.empty()) {
                    int32_t ori = static_cast<int32_t>(vals[0]);
                    if (ori >= 1 && ori <= 8) meta.orientation = ori;
                }
                break;
            case 330: // SubIFDs
                if (readNumericValues(r, vOff, type, count, vals)) {
                    for (double v : vals) {
                        if (v > 0 && v < static_cast<double>(r.size)) {
                            subIFDs.push_back(static_cast<size_t>(v));
                        }
                    }
                }
                break;
            case 33422: // CFAPattern (4 bytes for 2x2 Bayer)
                if (vOff != size_t(-1) && count >= 4 && r.inRange(vOff, 4)) {
                    int32_t ph = decodeCFAPattern(r.data[vOff], r.data[vOff + 1], r.data[vOff + 2], r.data[vOff + 3]);
                    if (ph != NBR_BAYER_UNKNOWN) meta.bayerPhase = ph;
                }
                break;
            case 50714: // BlackLevel
                if (readNumericValues(r, vOff, type, count, vals) && !vals.empty()) {
                    if (vals.size() == 1) {
                        float b = static_cast<float>(vals[0]);
                        meta.blackLevel[0] = meta.blackLevel[1] = meta.blackLevel[2] = meta.blackLevel[3] = b;
                    } else if (vals.size() >= 4) {
                        for (int k = 0; k < 4; ++k) meta.blackLevel[k] = static_cast<float>(vals[k]);
                    }
                }
                break;
            case 50717: // WhiteLevel
                if (readNumericValues(r, vOff, type, count, vals) && !vals.empty()) {
                    float wl = static_cast<float>(vals[0]);
                    if (wl > 255.0f && wl <= 65535.0f) meta.whiteLevel = wl;
                }
                break;
            case 50721: // ColorMatrix1 (9 entries)
                if (readNumericValues(r, vOff, type, count, vals) && vals.size() >= 9) {
                    for (int k = 0; k < 9; ++k) meta.colorMatrix1[k] = static_cast<float>(vals[k]);
                    meta.hasColorMatrix1 = 1;
                }
                break;
            case 50722: // ColorMatrix2 (9 entries)
                if (readNumericValues(r, vOff, type, count, vals) && vals.size() >= 9) {
                    for (int k = 0; k < 9; ++k) meta.colorMatrix2[k] = static_cast<float>(vals[k]);
                    meta.hasColorMatrix2 = 1;
                }
                break;
            case 50964: // ForwardMatrix1
                if (readNumericValues(r, vOff, type, count, vals) && vals.size() >= 9) {
                    for (int k = 0; k < 9; ++k) meta.forwardMatrix1[k] = static_cast<float>(vals[k]);
                    meta.hasForwardMatrix1 = 1;
                }
                break;
            case 50965: // ForwardMatrix2
                if (readNumericValues(r, vOff, type, count, vals) && vals.size() >= 9) {
                    for (int k = 0; k < 9; ++k) meta.forwardMatrix2[k] = static_cast<float>(vals[k]);
                    meta.hasForwardMatrix2 = 1;
                }
                break;
            case 50728: // AsShotNeutral (3 entries)
                if (readNumericValues(r, vOff, type, count, vals) && vals.size() >= 3) {
                    for (int k = 0; k < 3; ++k) {
                        meta.asShotNeutral[k] = static_cast<float>(std::clamp(vals[k], 0.05, 10.0));
                    }
                    meta.hasAsShotNeutral = 1;
                }
                break;
            case 50730: // BaselineExposure
                if (readNumericValues(r, vOff, type, count, vals) && !vals.empty()) {
                    meta.baselineExposure = static_cast<float>(std::clamp(vals[0], -6.0, 6.0));
                }
                break;
            case 50778: // CalibrationIlluminant1
                if (readNumericValues(r, vOff, type, count, vals) && !vals.empty()) {
                    meta.illuminant1 = static_cast<int32_t>(vals[0]);
                }
                break;
            case 50779: // CalibrationIlluminant2
                if (readNumericValues(r, vOff, type, count, vals) && !vals.empty()) {
                    meta.illuminant2 = static_cast<int32_t>(vals[0]);
                }
                break;
            case 50829: // ActiveArea (top, left, bottom, right)
                if (readNumericValues(r, vOff, type, count, vals) && vals.size() >= 4) {
                    meta.activeAreaTop    = static_cast<int32_t>(vals[0]);
                    meta.activeAreaLeft   = static_cast<int32_t>(vals[1]);
                    meta.activeAreaBottom = static_cast<int32_t>(vals[2]);
                    meta.activeAreaRight  = static_cast<int32_t>(vals[3]);
                }
                break;
            case 51009: // OpcodeList2 (big-endian GainMap stream)
                if (vOff != size_t(-1) && count >= 16 && r.inRange(vOff, count)) {
                    opcodeList2Ref.offset = vOff;
                    opcodeList2Ref.length = count;
                }
                break;
            case 51041: // NoiseProfile (2 or 6 doubles: S_0, O_0, ...)
                if (readNumericValues(r, vOff, type, count, vals) && vals.size() >= 2) {
                    if (vals.size() >= 6) {
                        for (int k = 0; k < 3; ++k) {
                            meta.noiseProfileS[k] = std::max(0.0, vals[k * 2]);
                            meta.noiseProfileO[k] = std::max(0.0, vals[k * 2 + 1]);
                        }
                    } else {
                        for (int k = 0; k < 3; ++k) {
                            meta.noiseProfileS[k] = std::max(0.0, vals[0]);
                            meta.noiseProfileO[k] = std::max(0.0, vals[1]);
                        }
                    }
                    meta.hasNoiseProfile = 1;
                }
                break;
            default:
                break;
        }
    }

    if ((ifdPhotometric == 32803 || isFullResRAWIFD || meta.rawWidth == 0) && ifdWidth > 0 && ifdHeight > 0) {
        if (ifdPhotometric == 32803 || ifdWidth >= meta.rawWidth) {
            meta.rawWidth = ifdWidth;
            meta.rawHeight = ifdHeight;
            if (ifdBits > 0) meta.bitsPerSample = ifdBits;
        }
    }

    for (size_t sub : subIFDs) {
        parseIFD(r, sub, depth + 1, meta, opcodeList2Ref, visitedOffsets);
    }

    // Follow IFD chain next pointer
    size_t nextPtrOffset = ifdOffset + tableBytes;
    if (r.inRange(nextPtrOffset, 4)) {
        uint32_t nextIFD = r.readU32(nextPtrOffset);
        if (nextIFD != 0 && nextIFD < r.size) {
            parseIFD(r, nextIFD, depth + 1, meta, opcodeList2Ref, visitedOffsets);
        }
    }
}

// Helper for writing little-endian TIFF tags
struct TIFFWriter {
    std::vector<uint8_t> buf;

    void writeU16(uint16_t v) {
        buf.push_back(static_cast<uint8_t>(v & 0xFF));
        buf.push_back(static_cast<uint8_t>((v >> 8) & 0xFF));
    }

    void writeU32(uint32_t v) {
        buf.push_back(static_cast<uint8_t>(v & 0xFF));
        buf.push_back(static_cast<uint8_t>((v >> 8) & 0xFF));
        buf.push_back(static_cast<uint8_t>((v >> 16) & 0xFF));
        buf.push_back(static_cast<uint8_t>((v >> 24) & 0xFF));
    }

    void writeS32(int32_t v) { writeU32(static_cast<uint32_t>(v)); }

    void patchU32(size_t offset, uint32_t v) {
        if (offset + 4 > buf.size()) return;
        buf[offset + 0] = static_cast<uint8_t>(v & 0xFF);
        buf[offset + 1] = static_cast<uint8_t>((v >> 8) & 0xFF);
        buf[offset + 2] = static_cast<uint8_t>((v >> 16) & 0xFF);
        buf[offset + 3] = static_cast<uint8_t>((v >> 24) & 0xFF);
    }
};

struct OutTag {
    uint16_t tag;
    uint16_t type;
    uint32_t count;
    std::vector<uint8_t> payload;
};

static void appendU16(std::vector<uint8_t>& v, uint16_t x) {
    v.push_back(static_cast<uint8_t>(x & 0xFF));
    v.push_back(static_cast<uint8_t>((x >> 8) & 0xFF));
}
static void appendU32(std::vector<uint8_t>& v, uint32_t x) {
    v.push_back(static_cast<uint8_t>(x & 0xFF));
    v.push_back(static_cast<uint8_t>((x >> 8) & 0xFF));
    v.push_back(static_cast<uint8_t>((x >> 16) & 0xFF));
    v.push_back(static_cast<uint8_t>((x >> 24) & 0xFF));
}
static void appendSRational(std::vector<uint8_t>& v, float val) {
    const int32_t den = 10000;
    int32_t num = static_cast<int32_t>(std::lround(std::clamp(val, -1000.0f, 1000.0f) * static_cast<float>(den)));
    appendU32(v, static_cast<uint32_t>(num));
    appendU32(v, static_cast<uint32_t>(den));
}
static void appendRational(std::vector<uint8_t>& v, double val) {
    const uint32_t den = 100000;
    uint32_t num = static_cast<uint32_t>(std::llround(std::clamp(val, 0.0, 10000.0) * static_cast<double>(den)));
    appendU32(v, num);
    appendU32(v, den);
}

} // namespace

extern "C" int32_t nbr_parse_dng_metadata(
    const uint8_t* dngBytes,
    int64_t byteLength,
    NBRDNGMetadata* outMeta,
    float* outGainMapRGBA32F,
    int32_t gainMapW,
    int32_t gainMapH
) {
    if (!outMeta) return 0;
    std::memset(outMeta, 0, sizeof(NBRDNGMetadata));
    outMeta->bayerPhase = NBR_BAYER_UNKNOWN;
    outMeta->orientation = 1;
    outMeta->bitsPerSample = 14;
    outMeta->whiteLevel = 16383.0f;
    outMeta->illuminant1 = 17; // Standard A fallback
    outMeta->illuminant2 = 21; // D65 fallback
    outMeta->asShotNeutral[0] = 0.55f;
    outMeta->asShotNeutral[1] = 1.00f;
    outMeta->asShotNeutral[2] = 0.65f;

    if (!dngBytes || byteLength < 16) return 0;

    bool le = false;
    if (dngBytes[0] == 'I' && dngBytes[1] == 'I') {
        le = true;
    } else if (dngBytes[0] == 'M' && dngBytes[1] == 'M') {
        le = false;
    } else {
        return 0;
    }

    ByteReader reader{ dngBytes, static_cast<size_t>(byteLength), le };
    uint16_t magic = reader.readU16(2);
    if (magic != 42) return 0;

    uint32_t firstIFD = reader.readU32(4);
    if (firstIFD == 0 || firstIFD >= reader.size) return 0;

    ParsedOpcodeRef opcodeRef;
    std::vector<size_t> visited;
    visited.reserve(16);
    parseIFD(reader, firstIFD, 0, *outMeta, opcodeRef, visited);

    if (outMeta->rawWidth > 0 && outMeta->rawHeight > 0 && outMeta->activeAreaRight == 0) {
        outMeta->activeAreaTop = 0;
        outMeta->activeAreaLeft = 0;
        outMeta->activeAreaBottom = outMeta->rawHeight;
        outMeta->activeAreaRight = outMeta->rawWidth;
    }

    if (opcodeRef.length > 0 && outGainMapRGBA32F && gainMapW > 0 && gainMapH > 0) {
        outMeta->gainMapWidth = gainMapW;
        outMeta->gainMapHeight = gainMapH;
        parseOpcodeList2GainMaps(
            reader, opcodeRef.offset, opcodeRef.length,
            outMeta->rawWidth, outMeta->rawHeight,
            outGainMapRGBA32F, gainMapW, gainMapH,
            &outMeta->hasGainMap
        );
    }

    outMeta->valid = 1;
    return 1;
}

extern "C" int64_t nbr_write_linear_rgb_dng(
    const uint16_t* linearRGB16Interleaved,
    int32_t width,
    int32_t height,
    const NBRDNGMetadata* calibrationMeta,
    float isoValue,
    double exposureTimeSeconds,
    uint8_t* outBuffer,
    int64_t outBufferCapacity
) {
    if (!linearRGB16Interleaved || width <= 0 || height <= 0 || width > 16384 || height > 16384) {
        return 0;
    }
    (void)isoValue;
    (void)exposureTimeSeconds;

    const size_t pixelBytes = static_cast<size_t>(width) * static_cast<size_t>(height) * 3ULL * sizeof(uint16_t);
    std::vector<OutTag> tags;
    tags.reserve(24);

    auto addU16Tag = [&](uint16_t tag, uint16_t val) {
        OutTag t{ tag, 3, 1, {} };
        appendU16(t.payload, val);
        tags.push_back(std::move(t));
    };
    auto addU32Tag = [&](uint16_t tag, uint32_t val) {
        OutTag t{ tag, 4, 1, {} };
        appendU32(t.payload, val);
        tags.push_back(std::move(t));
    };
    auto addASCIITag = [&](uint16_t tag, const char* str) {
        OutTag t{ tag, 2, static_cast<uint32_t>(std::strlen(str) + 1), {} };
        t.payload.assign(str, str + t.count);
        tags.push_back(std::move(t));
    };

    addU32Tag(254, 0); // NewSubfileType: full-resolution
    addU32Tag(256, static_cast<uint32_t>(width));
    addU32Tag(257, static_cast<uint32_t>(height));
    {
        OutTag t{ 258, 3, 3, {} }; // BitsPerSample: 16, 16, 16
        appendU16(t.payload, 16);
        appendU16(t.payload, 16);
        appendU16(t.payload, 16);
        tags.push_back(std::move(t));
    }
    addU16Tag(259, 1);     // Compression: Uncompressed
    addU16Tag(262, 34892); // PhotometricInterpretation: LinearRaw
    addASCIITag(271, "Apple");
    addASCIITag(272, "Direct RAW Multi-Frame");
    addU32Tag(273, 0);     // StripOffsets (patched below)
    int32_t ori = (calibrationMeta && calibrationMeta->orientation >= 1 && calibrationMeta->orientation <= 8)
        ? calibrationMeta->orientation : 1;
    addU16Tag(274, static_cast<uint16_t>(ori));
    addU16Tag(277, 3);     // SamplesPerPixel = 3 (Linear RGB)
    addU32Tag(278, static_cast<uint32_t>(height)); // RowsPerStrip
    addU32Tag(279, static_cast<uint32_t>(pixelBytes)); // StripByteCounts
    addU16Tag(284, 1);     // PlanarConfiguration: Chunky RGB
    addASCIITag(305, "Align Studio Direct RAW");

    {
        OutTag t{ 50706, 1, 4, { 1, 4, 0, 0 } }; // DNGVersion 1.4.0.0
        tags.push_back(std::move(t));
    }
    {
        OutTag t{ 50707, 1, 4, { 1, 4, 0, 0 } }; // DNGBackwardVersion 1.4.0.0
        tags.push_back(std::move(t));
    }
    addASCIITag(50708, "Align Direct RAW Linear"); // UniqueCameraModel

    {
        OutTag t{ 50714, 4, 3, {} }; // BlackLevel = 0,0,0 (already black-subtracted linear!)
        appendU32(t.payload, 0);
        appendU32(t.payload, 0);
        appendU32(t.payload, 0);
        tags.push_back(std::move(t));
    }
    {
        OutTag t{ 50717, 4, 3, {} }; // WhiteLevel = 65535
        appendU32(t.payload, 65535);
        appendU32(t.payload, 65535);
        appendU32(t.payload, 65535);
        tags.push_back(std::move(t));
    }

    // ColorMatrix1 (required by Adobe DNG spec!)
    {
        static const float kDefaultXYZtoCam[9] = {
            1.0f, 0.0f, 0.0f,
            0.0f, 1.0f, 0.0f,
            0.0f, 0.0f, 1.0f
        };
        const float* cm1 = (calibrationMeta && calibrationMeta->hasColorMatrix1)
            ? calibrationMeta->colorMatrix1 : kDefaultXYZtoCam;
        OutTag t{ 50721, 10, 9, {} };
        for (int k = 0; k < 9; ++k) appendSRational(t.payload, cm1[k]);
        tags.push_back(std::move(t));
    }
    if (calibrationMeta && calibrationMeta->hasColorMatrix2) {
        OutTag t{ 50722, 10, 9, {} };
        for (int k = 0; k < 9; ++k) appendSRational(t.payload, calibrationMeta->colorMatrix2[k]);
        tags.push_back(std::move(t));
    }
    {
        OutTag t{ 50728, 5, 3, {} }; // AsShotNeutral
        for (int k = 0; k < 3; ++k) {
            double v = (calibrationMeta && calibrationMeta->hasAsShotNeutral) ? calibrationMeta->asShotNeutral[k] : 1.0;
            appendRational(t.payload, v);
        }
        tags.push_back(std::move(t));
    }
    {
        OutTag t{ 50730, 10, 1, {} }; // BaselineExposure
        appendSRational(t.payload, calibrationMeta ? calibrationMeta->baselineExposure : 0.0f);
        tags.push_back(std::move(t));
    }
    addU16Tag(50778, static_cast<uint16_t>(calibrationMeta ? calibrationMeta->illuminant1 : 21));
    if (calibrationMeta && calibrationMeta->hasColorMatrix2) {
        addU16Tag(50779, static_cast<uint16_t>(calibrationMeta->illuminant2));
    }
    if (calibrationMeta && calibrationMeta->hasForwardMatrix1) {
        OutTag t{ 50964, 10, 9, {} };
        for (int k = 0; k < 9; ++k) appendSRational(t.payload, calibrationMeta->forwardMatrix1[k]);
        tags.push_back(std::move(t));
    }
    if (calibrationMeta && calibrationMeta->hasForwardMatrix2) {
        OutTag t{ 50965, 10, 9, {} };
        for (int k = 0; k < 9; ++k) appendSRational(t.payload, calibrationMeta->forwardMatrix2[k]);
        tags.push_back(std::move(t));
    }

    // TIFF requires IFD entries sorted strictly by ascending tag ID!
    std::sort(tags.begin(), tags.end(), [](const OutTag& a, const OutTag& b) {
        return a.tag < b.tag;
    });

    // Layout: [Header 8B] [IFD: 2 + 12*N + 4] [External tag values] [4-byte aligned pixel strip]
    const size_t ifdOffset = 8;
    const size_t ifdSize = 2 + tags.size() * 12 + 4;
    size_t extOffset = ifdOffset + ifdSize;
    std::vector<size_t> extOffsets(tags.size(), 0);
    for (size_t i = 0; i < tags.size(); ++i) {
        if (tags[i].payload.size() > 4) {
            extOffsets[i] = extOffset;
            extOffset += tags[i].payload.size();
            if (extOffset & 1) extOffset += 1; // word-align TIFF data
        }
    }
    const size_t pixelOffset = (extOffset + 3) & ~size_t(3);
    const size_t totalBytes = pixelOffset + pixelBytes;

    if (!outBuffer) {
        return static_cast<int64_t>(totalBytes);
    }
    if (outBufferCapacity < static_cast<int64_t>(totalBytes)) {
        return 0;
    }

    TIFFWriter w;
    w.buf.reserve(pixelOffset);
    w.buf.push_back('I');
    w.buf.push_back('I');
    w.writeU16(42);
    w.writeU32(static_cast<uint32_t>(ifdOffset));
    w.writeU16(static_cast<uint16_t>(tags.size()));

    for (size_t i = 0; i < tags.size(); ++i) {
        const auto& t = tags[i];
        w.writeU16(t.tag);
        w.writeU16(t.type);
        w.writeU32(t.count);
        if (t.tag == 273) {
            w.writeU32(static_cast<uint32_t>(pixelOffset));
        } else if (t.payload.size() <= 4) {
            for (size_t b = 0; b < 4; ++b) {
                w.buf.push_back(b < t.payload.size() ? t.payload[b] : 0);
            }
        } else {
            w.writeU32(static_cast<uint32_t>(extOffsets[i]));
        }
    }
    w.writeU32(0); // Next IFD = 0

    for (size_t i = 0; i < tags.size(); ++i) {
        if (tags[i].payload.size() > 4) {
            w.buf.insert(w.buf.end(), tags[i].payload.begin(), tags[i].payload.end());
            if (w.buf.size() & 1) w.buf.push_back(0);
        }
    }
    while (w.buf.size() < pixelOffset) w.buf.push_back(0);

    std::memcpy(outBuffer, w.buf.data(), w.buf.size());
    std::memcpy(outBuffer + pixelOffset, linearRGB16Interleaved, pixelBytes);
    return static_cast<int64_t>(totalBytes);
}
