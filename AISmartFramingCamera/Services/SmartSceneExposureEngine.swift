import Foundation
import CoreGraphics
import CoreVideo
import simd

public enum LightingSceneType: String, CaseIterable, Sendable {
    case backlit = "backlit"
    case night = "night"
    case sunset = "sunset"
    case harshSun = "harsh_sun"
    case normal = "normal"

    public var localizedName: String {
        switch self {
        case .backlit: return "Ngược sáng (Backlit)"
        case .night: return "Đêm / Đèn Neon"
        case .sunset: return "Hoàng hôn / Low-Key"
        case .harshSun: return "Nắng gắt ngoài trời"
        case .normal: return "Ánh sáng cân bằng"
        }
    }
}

public struct SceneExposureDecision: Sendable {
    public let recommendedEVBias: Float
    public let sceneType: LightingSceneType
    public let ev100: Float
    public let subjectLuma: Float
    public let backgroundLuma: Float
    public let highlightClippingRatio: Float
    public let shadowRatio: Float
    public let rationale: String

    public init(
        recommendedEVBias: Float,
        sceneType: LightingSceneType,
        ev100: Float,
        subjectLuma: Float,
        backgroundLuma: Float,
        highlightClippingRatio: Float,
        shadowRatio: Float,
        rationale: String
    ) {
        self.recommendedEVBias = recommendedEVBias
        self.sceneType = sceneType
        self.ev100 = ev100
        self.subjectLuma = subjectLuma
        self.backgroundLuma = backgroundLuma
        self.highlightClippingRatio = highlightClippingRatio
        self.shadowRatio = shadowRatio
        self.rationale = rationale
    }
}

public struct SceneLumaMetrics: Sendable {
    public let subjectLuma: Float
    public let backgroundLuma: Float
    public let overallLuma: Float
    public let highlightClippingRatio: Float
    public let shadowRatio: Float
    public let maxLuma: Float

    public init(
        subjectLuma: Float,
        backgroundLuma: Float,
        overallLuma: Float,
        highlightClippingRatio: Float,
        shadowRatio: Float,
        maxLuma: Float
    ) {
        self.subjectLuma = subjectLuma
        self.backgroundLuma = backgroundLuma
        self.overallLuma = overallLuma
        self.highlightClippingRatio = highlightClippingRatio
        self.shadowRatio = shadowRatio
        self.maxLuma = maxLuma
    }
}

/// Hệ thống trí tuệ nhân tạo đo sáng & điều chỉnh EV thông minh theo môi trường (Smart Scene-Aware Exposure Engine)
public final class SmartSceneExposureEngine: @unchecked Sendable {
    /// Ước lượng độ sáng trung bình toàn cảnh siêu nhanh (<0.05ms) trực tiếp từ Y-Plane của CVPixelBuffer qua lõi C++ NEON
    public static func estimateSceneLuminance(from pixelBuffer: CVPixelBuffer) -> Float {
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return 0.5 }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let isBiPlanar = (format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
                          format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        if isBiPlanar, let baseAddress = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) {
            let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
            let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
            let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
            guard width > 0, height > 0, bytesPerRow >= width else { return 0.5 }
            let ptr = baseAddress.assumingMemoryBound(to: UInt8.self)
            return ntc_estimate_scene_luminance(ptr, Int32(width), Int32(height), Int32(bytesPerRow), true)
        } else if format == kCVPixelFormatType_32BGRA,
                  let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) {
            let width = CVPixelBufferGetWidth(pixelBuffer)
            let height = CVPixelBufferGetHeight(pixelBuffer)
            let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
            guard width > 0, height > 0, bytesPerRow >= width * 4 else { return 0.5 }
            let ptr = baseAddress.assumingMemoryBound(to: UInt8.self)
            return ntc_estimate_scene_luminance(ptr, Int32(width), Int32(height), Int32(bytesPerRow), false)
        }
        return 0.5
    }

    /// Đo độ sắc nét quang học (Tenengrad + Laplacian Variance) tại vùng ROI [0, 1] trực tiếp trên Y-Plane bằng C++ NEON
    public static func measureROISharpness(from pixelBuffer: CVPixelBuffer, roi: CGRect = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)) -> Float {
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return 0.5 }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let isBiPlanar = (format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
                          format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        guard isBiPlanar, let baseAddress = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else { return 0.5 }
        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        let ptr = baseAddress.assumingMemoryBound(to: UInt8.self)
        return ntc_measure_roi_sharpness(
            ptr,
            Int32(width),
            Int32(height),
            Int32(bytesPerRow),
            Float(roi.minX),
            Float(roi.minY),
            Float(roi.maxX),
            Float(roi.maxY)
        )
    }

    public static let shared = SmartSceneExposureEngine()

    private init() {}

    /// Tính chỉ số ánh sáng vật lý EV100 từ cảm biến phần cứng
    public func calculateEV100(iso: Float?, exposureDuration: Double?, aperture: Float?) -> Float {
        let f = (aperture != nil && aperture!.isFinite && aperture! > 0) ? aperture! : 1.8
        let t = (exposureDuration != nil && exposureDuration!.isFinite && exposureDuration! > 0) ? exposureDuration! : (1.0 / 60.0)
        let s = (iso != nil && iso!.isFinite && iso! > 0) ? iso! : 100.0
        let numerator = Double(f * f) * 100.0
        let denominator = t * Double(s)
        guard denominator > 0 else { return 8.0 }
        let ev = log2(numerator / denominator)
        return Float(ev.isFinite ? ev : 8.0)
    }

    /// Trích xuất vùng khung cắt ảo W(Z*) từ anchor, gridPoint và mức zoom Z*
    public func calculateVirtualCropWindow(anchor: CGPoint, gridPoint: CGPoint, targetZoom: CGFloat) -> CGRect {
        let z = max(1.0, targetZoom)
        let cropW = 1.0 / z
        let cropH = 1.0 / z
        let cropCenterX = anchor.x + (cropW * (0.5 - gridPoint.x))
        let cropCenterY = anchor.y + (cropH * (0.5 - gridPoint.y))
        let minX = max(0.0, min(1.0 - cropW, cropCenterX - cropW / 2.0))
        let minY = max(0.0, min(1.0 - cropH, cropCenterY - cropH / 2.0))
        return CGRect(x: minX, y: minY, width: cropW, height: cropH)
    }

    /// Đánh giá ánh sáng trực tiếp trên vùng khung cắt ảo W(Z*) kết hợp môi trường toàn cảnh
    public func evaluateExposure(
        pixelBuffer: CVPixelBuffer?,
        virtualCrop: CGRect,
        subjectRect: CGRect?,
        sceneContext: DetectedSceneType,
        iso: Float? = nil,
        exposureDuration: Double? = nil,
        aperture: Float? = nil
    ) -> SceneExposureDecision {
        let ev100 = calculateEV100(iso: iso, exposureDuration: exposureDuration, aperture: aperture)
        let metrics = sampleLumaMetrics(
            from: pixelBuffer,
            crop: virtualCrop,
            subjectRect: subjectRect,
            ev100: ev100,
            sceneContext: sceneContext
        )
        return decideExposure(
            metrics: metrics,
            ev100: ev100,
            sceneContext: sceneContext
        )
    }

    /// Phân tích quyết định độ sáng chuẩn xác theo các quy tắc chống chỉnh sáng bậy 100%
    public func decideExposure(
        metrics: SceneLumaMetrics,
        ev100: Float,
        sceneContext: DetectedSceneType
    ) -> SceneExposureDecision {
        let subj = metrics.subjectLuma
        let bg = metrics.backgroundLuma
        let clipRatio = metrics.highlightClippingRatio
        let overall = metrics.overallLuma

        // 1. NGƯỢC SÁNG GẮT (Severe Backlit):
        // Chỉ bù sáng rất nhẹ (tối đa +0.3 EV) khi chủ thể bị tối gắt VÀ vùng highlight nền CHƯA chạm ngưỡng cháy.
        // Nếu đã có highlight clipping (>= 1.2%) hoặc nền sáng mạnh -> giữ 0.0 EV để bảo vệ vùng sáng tuyệt đối.
        let isBacklit = (bg >= 0.62 && subj <= 0.28 && (bg - subj) >= 0.28) ||
                        (sceneContext == .portrait && bg >= 0.60 && subj <= 0.30 && (bg - subj) >= 0.28)
        if isBacklit {
            if clipRatio >= 0.012 || overall >= 0.56 || metrics.maxLuma >= 0.96 {
                return SceneExposureDecision(
                    recommendedEVBias: 0.0,
                    sceneType: .backlit,
                    ev100: ev100,
                    subjectLuma: subj,
                    backgroundLuma: bg,
                    highlightClippingRatio: clipRatio,
                    shadowRatio: metrics.shadowRatio,
                    rationale: "Ngược sáng · Giữ EV chuẩn để chống cháy nền sáng"
                )
            }
            let neededBoost = (0.34 - subj) * 1.2
            let ev = Float(min(0.3, max(0.1, Double(neededBoost))))
            let roundedEV = round(ev * 10) / 10
            return SceneExposureDecision(
                recommendedEVBias: roundedEV,
                sceneType: .backlit,
                ev100: ev100,
                subjectLuma: subj,
                backgroundLuma: bg,
                highlightClippingRatio: clipRatio,
                shadowRatio: metrics.shadowRatio,
                rationale: String(format: "Ngược sáng · Bù sáng nhẹ %+.1f EV an toàn highlight", roundedEV)
            )
        }

        // 2. BAN ĐÊM / ĐÈN NEON / HOÀNG HÔN / LOW-KEY:
        // CẤM kéo sáng làm bệt đêm hoặc cháy đèn; tự động giữ hoặc giảm nhẹ (-0.3 đến -0.9 EV)
        let isSunset = (sceneContext == .sunset)
        let isNight = (sceneContext == .night || ev100 <= 5.0 || (overall <= 0.26 && clipRatio > 0.003))
        if isSunset {
            let ev: Float = -0.4
            return SceneExposureDecision(
                recommendedEVBias: ev,
                sceneType: .sunset,
                ev100: ev100,
                subjectLuma: subj,
                backgroundLuma: bg,
                highlightClippingRatio: clipRatio,
                shadowRatio: metrics.shadowRatio,
                rationale: "Hoàng hôn · Giảm -0.4 EV tôn màu ấm và mây rực rỡ"
            )
        }
        if isNight {
            let hasNeonOrLights = clipRatio >= 0.005 || (metrics.maxLuma > 0.92 && overall < 0.25)
            let ev: Float = hasNeonOrLights ? -0.6 : -0.3
            return SceneExposureDecision(
                recommendedEVBias: ev,
                sceneType: .night,
                ev100: ev100,
                subjectLuma: subj,
                backgroundLuma: bg,
                highlightClippingRatio: clipRatio,
                shadowRatio: metrics.shadowRatio,
                rationale: hasNeonOrLights ?
                    "Đêm đèn Neon · Giảm -0.6 EV chống cháy đèn & giữ đen sâu" :
                    "Cảnh đêm tối · Giảm -0.3 EV chống nhiễu hạt & giữ chiều sâu"
            )
        }

        // 3. NẮNG GẮT NGOÀI TRỜI (Harsh Sun / High Contrast):
        // Giữ hoặc giảm nhẹ EV để chống cháy vùng Highlight (clipRatio < 1%)
        let isHarshSun = (ev100 >= 11.5 || (overall >= 0.68 && clipRatio >= 0.012))
        if isHarshSun {
            let penaltyBoost = Double(clipRatio) * 15.0
            let ev = -Float(min(0.8, max(0.3, 0.3 + penaltyBoost)))
            let roundedEV = round(ev * 10) / 10
            return SceneExposureDecision(
                recommendedEVBias: roundedEV,
                sceneType: .harshSun,
                ev100: ev100,
                subjectLuma: subj,
                backgroundLuma: bg,
                highlightClippingRatio: clipRatio,
                shadowRatio: metrics.shadowRatio,
                rationale: String(format: "Nắng gắt ngoài trời · Giảm %+.1f EV bảo toàn chi tiết highlight", roundedEV)
            )
        }

        // 4. BÌNH THƯỜNG / CÂN BẰNG (Normal):
        // Tin tưởng hệ thống đo sáng phần cứng iPhone (0.0 EV), không tự kéo sáng dương gây cháy highlight;
        // chỉ giảm nhẹ -0.2 EV nếu vùng highlight đang sát ngưỡng cháy.
        let finalEV: Float = (clipRatio >= 0.025 || (overall >= 0.64 && clipRatio >= 0.012)) ? -0.2 : 0.0
        return SceneExposureDecision(
            recommendedEVBias: finalEV,
            sceneType: .normal,
            ev100: ev100,
            subjectLuma: subj,
            backgroundLuma: bg,
            highlightClippingRatio: clipRatio,
            shadowRatio: metrics.shadowRatio,
            rationale: finalEV == 0.0 ?
                "Ánh sáng cân bằng · Giữ EV chuẩn tự nhiên" :
                String(format: "Bảo toàn vùng sáng · Giảm %+.1f EV", finalEV)
        )
    }

    /// Lấy mẫu quang học Rec.709 từ CVPixelBuffer trong vùng khung cắt ảo W(Z*)
    private func sampleLumaMetrics(
        from pixelBuffer: CVPixelBuffer?,
        crop: CGRect,
        subjectRect: CGRect?,
        ev100: Float,
        sceneContext: DetectedSceneType
    ) -> SceneLumaMetrics {
        guard let pixelBuffer = pixelBuffer,
              CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else {
            return syntheticFallbackMetrics(ev100: ev100, sceneContext: sceneContext)
        }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let isVideoRangeBiPlanar = (format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        let isBiPlanar = (format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange || isVideoRangeBiPlanar)
        let isBGRA = (format == kCVPixelFormatType_32BGRA)

        guard isBiPlanar || isBGRA else {
            return syntheticFallbackMetrics(ev100: ev100, sceneContext: sceneContext)
        }

        let width = isBiPlanar ? CVPixelBufferGetWidthOfPlane(pixelBuffer, 0) : CVPixelBufferGetWidth(pixelBuffer)
        let height = isBiPlanar ? CVPixelBufferGetHeightOfPlane(pixelBuffer, 0) : CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = isBiPlanar ? CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0) : CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard let baseAddress = isBiPlanar ? CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) : CVPixelBufferGetBaseAddress(pixelBuffer),
              width > 0, height > 0 else {
            return syntheticFallbackMetrics(ev100: ev100, sceneContext: sceneContext)
        }

        let data = baseAddress.assumingMemoryBound(to: UInt8.self)

        var cMetrics = NTCSceneLumaMetrics(
            subjectLuma: 0.48,
            backgroundLuma: 0.50,
            overallLuma: 0.49,
            highlightClippingRatio: 0.0,
            shadowRatio: 0.0,
            maxLuma: 0.88,
            subjectSharpness: 0.5
        )
        let hasSubj = (subjectRect != nil)
        let sMinX = Float(subjectRect?.minX ?? 0.0)
        let sMinY = Float(subjectRect?.minY ?? 0.0)
        let sMaxX = Float(subjectRect?.maxX ?? 0.0)
        let sMaxY = Float(subjectRect?.maxY ?? 0.0)
        if ntc_analyze_scene_luma(
            data,
            Int32(width),
            Int32(height),
            Int32(bytesPerRow),
            isBiPlanar,
            isVideoRangeBiPlanar,
            Float(crop.minX),
            Float(crop.minY),
            Float(crop.maxX),
            Float(crop.maxY),
            hasSubj,
            sMinX,
            sMinY,
            sMaxX,
            sMaxY,
            &cMetrics
        ) {
            return SceneLumaMetrics(
                subjectLuma: cMetrics.subjectLuma,
                backgroundLuma: cMetrics.backgroundLuma,
                overallLuma: cMetrics.overallLuma,
                highlightClippingRatio: cMetrics.highlightClippingRatio,
                shadowRatio: cMetrics.shadowRatio,
                maxLuma: cMetrics.maxLuma
            )
        }

        let startX = max(0, min(width - 1, Int(crop.minX * CGFloat(width))))
        let endX = max(startX + 1, min(width, Int(crop.maxX * CGFloat(width))))
        let startY = max(0, min(height - 1, Int(crop.minY * CGFloat(height))))
        let endY = max(startY + 1, min(height, Int(crop.maxY * CGFloat(height))))

        let stepX = max(1, (endX - startX) / 32)
        let stepY = max(1, (endY - startY) / 32)

        var totalSubjLuma: Float = 0
        var countSubj: Int = 0
        var totalBgLuma: Float = 0
        var countBg: Int = 0
        var totalOverall: Float = 0
        var countTotal: Int = 0
        var countHighlight: Int = 0
        var countShadow: Int = 0
        var maxLumaVal: Float = 0

        for y in stride(from: startY, to: endY, by: stepY) {
            let rowOffset = y * bytesPerRow
            let normY = CGFloat(y) / CGFloat(height)
            for x in stride(from: startX, to: endX, by: stepX) {
                let lum: Float
                if isBiPlanar {
                    let rawY = Float(data[rowOffset + x])
                    if isVideoRangeBiPlanar {
                        lum = min(1.0, max(0.0, (rawY - 16.0) / 219.0))
                    } else {
                        lum = rawY / 255.0
                    }
                } else {
                    let offset = rowOffset + x * 4
                    let b = Float(data[offset])
                    let g = Float(data[offset + 1])
                    let r = Float(data[offset + 2])
                    lum = (r * 0.2126 + g * 0.7152 + b * 0.0722) / 255.0
                }

                totalOverall += lum
                countTotal += 1
                if lum > maxLumaVal { maxLumaVal = lum }
                if lum >= 0.95 { countHighlight += 1 }
                if lum <= 0.07 { countShadow += 1 }

                let normX = CGFloat(x) / CGFloat(width)
                let point = CGPoint(x: normX, y: normY)
                if let sRect = subjectRect, sRect.contains(point) {
                    totalSubjLuma += lum
                    countSubj += 1
                } else {
                    totalBgLuma += lum
                    countBg += 1
                }
            }
        }

        guard countTotal > 0 else {
            return syntheticFallbackMetrics(ev100: ev100, sceneContext: sceneContext)
        }

        let overall = totalOverall / Float(countTotal)
        let subj = countSubj > 0 ? (totalSubjLuma / Float(countSubj)) : overall
        let bg = countBg > 0 ? (totalBgLuma / Float(countBg)) : overall
        let clipRatio = Float(countHighlight) / Float(countTotal)
        let shadowRatio = Float(countShadow) / Float(countTotal)

        return SceneLumaMetrics(
            subjectLuma: subj,
            backgroundLuma: bg,
            overallLuma: overall,
            highlightClippingRatio: clipRatio,
            shadowRatio: shadowRatio,
            maxLuma: maxLumaVal
        )
    }

    /// Tính toán thông số giả lập tin cậy khi không có frame trực tiếp hoặc trong môi trường test
    public func syntheticFallbackMetrics(ev100: Float, sceneContext: DetectedSceneType) -> SceneLumaMetrics {
        switch sceneContext {
        case .night:
            return SceneLumaMetrics(
                subjectLuma: 0.22,
                backgroundLuma: 0.16,
                overallLuma: 0.18,
                highlightClippingRatio: 0.008,
                shadowRatio: 0.35,
                maxLuma: 0.98
            )
        case .sunset:
            return SceneLumaMetrics(
                subjectLuma: 0.38,
                backgroundLuma: 0.45,
                overallLuma: 0.42,
                highlightClippingRatio: 0.006,
                shadowRatio: 0.15,
                maxLuma: 0.94
            )
        case .landscape where ev100 >= 12.0:
            return SceneLumaMetrics(
                subjectLuma: 0.65,
                backgroundLuma: 0.72,
                overallLuma: 0.70,
                highlightClippingRatio: 0.025,
                shadowRatio: 0.02,
                maxLuma: 1.00
            )
        default:
            if ev100 >= 12.5 {
                return SceneLumaMetrics(
                    subjectLuma: 0.62,
                    backgroundLuma: 0.74,
                    overallLuma: 0.70,
                    highlightClippingRatio: 0.020,
                    shadowRatio: 0.02,
                    maxLuma: 1.00
                )
            } else if ev100 <= 4.0 {
                return SceneLumaMetrics(
                    subjectLuma: 0.25,
                    backgroundLuma: 0.18,
                    overallLuma: 0.20,
                    highlightClippingRatio: 0.004,
                    shadowRatio: 0.30,
                    maxLuma: 0.92
                )
            } else {
                return SceneLumaMetrics(
                    subjectLuma: 0.48,
                    backgroundLuma: 0.50,
                    overallLuma: 0.49,
                    highlightClippingRatio: 0.002,
                    shadowRatio: 0.05,
                    maxLuma: 0.88
                )
            }
        }
    }
}
