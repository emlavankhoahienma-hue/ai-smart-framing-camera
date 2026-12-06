//
//  AISharpenPhotoService.swift
//  AISmartFramingCamera
//
//  Multi-Provider Generative + C++20 Optical Photo Sharpening Service ("Làm nét ảnh").
//
//  Tier 1 (Real Generative Image-to-Image via AIImageEditGateway + C++20 Full-Res Fusion):
//    - Priority 1: Pollinations (flux.2-klein-4b -> flux.1-kontext-pro -> mai-image-2.7-flash,
//                  Free Pollen / Quest eligible!)
//    - Priority 2: Google Gemini Paid (gemini-3.1-flash-lite-image -> gemini-nano-banana-2.1)
//    - Priority 3: OpenRouter Image Output
//    - Fusion:     C++20 nas_fuse_ai_detail_bgra (keeps 100% original 12MP/48MP resolution,
//                  Display P3 chrominance, patch-NCC hallucination gate, anti-halo clamp)
//
//  Tier 2 (Google Gemini Free Tier Fallback — auto-routed with zero wasted 429 retries):
//    - Primary:    gemini-3.5-flash-lite (MEDIA_RESOLUTION_MEDIUM @ 768px, ~1.4s, ~850 tokens, $0)
//    - Fallback:   gemini-3.1-flash-lite
//    - Restore:    C++20 nas_optical_restore_bgra (tiled ~18MB peak RAM, resolution-invariant
//                  À-Trous Laplacian + Richardson-Lucy deconvolution, skin protection, anti-halo)
//

import Foundation
import CoreGraphics
import ImageIO
import UIKit
import UniformTypeIdentifiers

public enum AISharpenTier: Sendable, Equatable {
    case nativeImageFusion(provider: AICloudProvider, model: String)
    case visionGuidedOptical(model: String)

    public var shortLabel: String {
        switch self {
        case .nativeImageFusion(let provider, let model):
            return "\(provider.shortBadge) (\(model))"
        case .visionGuidedOptical(let model):
            return "Gemini Optical (\(model))"
        }
    }
}

public struct AISharpenPhotoResult: @unchecked Sendable {
    public let photoID: UUID
    public let sharpenedImage: CGImage
    public let sharpenedRevealProxyCGImage: CGImage
    public let sharpenedDisplayUIImage: UIImage
    public let sharpenedMiniMapUIImage: UIImage
    public let encodedData: Data?
    public let focalPoint: CGPoint
    public let tier: AISharpenTier
    public let metrics: NASMetricsC
    public let totalElapsedMs: Int
    public let totalTokens: Int

    public init(
        photoID: UUID,
        sharpenedImage: CGImage,
        sharpenedRevealProxyCGImage: CGImage,
        sharpenedDisplayUIImage: UIImage,
        sharpenedMiniMapUIImage: UIImage,
        encodedData: Data?,
        focalPoint: CGPoint,
        tier: AISharpenTier,
        metrics: NASMetricsC,
        totalElapsedMs: Int,
        totalTokens: Int
    ) {
        self.photoID = photoID
        self.sharpenedImage = sharpenedImage
        self.sharpenedRevealProxyCGImage = sharpenedRevealProxyCGImage
        self.sharpenedDisplayUIImage = sharpenedDisplayUIImage
        self.sharpenedMiniMapUIImage = sharpenedMiniMapUIImage
        self.encodedData = encodedData
        self.focalPoint = focalPoint
        self.tier = tier
        self.metrics = metrics
        self.totalElapsedMs = totalElapsedMs
        self.totalTokens = totalTokens
    }
}

public enum AISharpenPhotoError: LocalizedError {
    case noGeminiAPIKey
    case offline
    case invalidImage
    case apiError(statusCode: Int, message: String)
    case emptyModelResponse
    case nativeProcessingFailed
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .noGeminiAPIKey:
            return "Chưa có khóa Pollinations hoặc Gemini trong Động cơ AI."
        case .offline:
            return "Không có kết nối mạng để chạy Làm nét ảnh."
        case .invalidImage:
            return "Không thể chuẩn bị dữ liệu ảnh."
        case .apiError(let code, let msg):
            return "Gemini API lỗi (\(code)): \(msg)"
        case .emptyModelResponse:
            return "Gemini không trả về kết quả hợp lệ."
        case .nativeProcessingFailed:
            return "Lỗi xử lý quang học C++20."
        case .cancelled:
            return "Đã hủy làm nét ảnh."
        }
    }
}

public final class AISharpenPhotoService: @unchecked Sendable {
    public static let shared = AISharpenPhotoService()

    private static let tier2Models = [
        "gemini-3.5-flash-lite",
        "gemini-3.1-flash-lite"
    ]

    private let session: URLSession

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 14.0
        config.timeoutIntervalForResource = 22.0
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 2
        self.session = URLSession(configuration: config)
    }

    // MARK: - Optical Diagnostics Prompt (Tier 2 Fallback)

    private static let tier2OpticalDiagnosticsPrompt = """
Senior optical restoration engineer: diagnose true blur, sensor noise, skin areas, and primary in-focus subject for C++20 Richardson-Lucy deconvolution + multi-scale restoration (crisp authentic micro-detail, zero waxy smoothing, zero halos).
Boxes=[ymin,xmin,ymax,xmax] in 0..1000 (max 4 each).
Return ONLY valid JSON:
{"blur_type":"none|defocus|motion|soft_lens|mixed","blur_severity":0..1,"defocus_radius_px":0..2.8,"motion_angle_deg":0..180,"motion_length_px":0..7,"noise_level":0..1,"detail_gain":0.35..0.92,"micro_contrast":0.10..0.45,"has_skin":bool,"skin_boxes":[[ymin,xmin,ymax,xmax]],"focus_boxes":[[ymin,xmin,ymax,xmax]]}
RULES:
- Inspect real fine edges (eyes, hair, glass rims, typography, fabric weave). Handheld smartphone/indoor photos usually have soft_lens or slight motion/defocus (blur_severity 0.40..0.78, detail_gain 0.58..0.86); do NOT under-report soft photos as "none".
- Only set blur_severity <= 0.25 if micro-edges are already razor-sharp.
- Estimate real sensor ISO noise accurately (indoor/night -> noise_level 0.25..0.65, bright daylight -> 0.05..0.18).
- Keep skin_boxes tight ONLY around human faces/skin; keep focus_boxes tight around the main in-focus subject so optical restoration prioritizes subject sharpness over background bokeh.
"""

    // MARK: - Public Entrypoint

    /// Runs the Multi-Provider Generative + C++20 optical sharpening pipeline on a background thread.
    /// Does NOT touch UI; caller updates preview/storage/Photos on MainActor.
    public func sharpenPhoto(
        photoID: UUID,
        sourceImage: CGImage,
        apiKey rawAPIKey: String,
        saveFormat: PhotoSaveFormat,
        rawSourceData: Data?,
        postProcess: (@Sendable (CGImage) -> CGImage)? = nil
    ) async throws -> AISharpenPhotoResult {
        let startTime = Date()
        let geminiKey = rawAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasAnyKey = !geminiKey.isEmpty || GeminiService.shared.hasImageEditProviderKey
        guard hasAnyKey else {
            throw AISharpenPhotoError.noGeminiAPIKey
        }
        guard NetworkMonitor.shared.checkConnection().isConnected else {
            throw AISharpenPhotoError.offline
        }
        try Task.checkCancellation()

        var sharpenedBaseCG: CGImage?
        var metrics = NASMetricsC.zero
        var chosenTier: AISharpenTier?
        var focalPoint = CGPoint(x: 0.5, y: 0.45)
        var usedTokens = 0
        var tier1Error: Error?

        // --- TIER 1: Real Multi-Provider Generative Image-to-Image + C++20 Full-Res Detail Fusion ---
        // Priority: Pollinations (FLUX.2 Klein / FLUX.1 Kontext Pro / MAI 2.7) -> Gemini Paid -> OpenRouter
        if GeminiService.shared.hasImageEditProviderKey {
            do {
                let gatewayResult = try await AIImageEditGateway.shared.executeImageEdit(
                    cleanImage: sourceImage,
                    maskGuideImage: nil,
                    task: .opticalSharpen,
                    preferredWidth: min(1024, sourceImage.width),
                    preferredHeight: min(1024, sourceImage.height)
                )
                try Task.checkCancellation()
                if let fused = NativeAISharpenBridge.fuseAIDetail(
                    original: sourceImage,
                    aiEnhanced: gatewayResult.image,
                    params: NASFusionParamsC()
                ) {
                    sharpenedBaseCG = fused.image
                    metrics = fused.metrics
                    chosenTier = .nativeImageFusion(
                        provider: gatewayResult.provider,
                        model: gatewayResult.modelUsed
                    )
                    usedTokens = gatewayResult.totalTokens
                }
            } catch {
                if error is CancellationError { throw AISharpenPhotoError.cancelled }
                tier1Error = error
                CameraLogger.info(
                    "AISharpen Tier1 gateway fallback to Tier2 Optical: \(error.localizedDescription)",
                    category: .ai
                )
            }
        }

        // --- TIER 2: Free-Tier Gemini Vision Optical Diagnostics + C++20 Deconvolution & Multi-Scale Restore ---
        if sharpenedBaseCG == nil {
            guard !geminiKey.isEmpty else {
                if let err = tier1Error {
                    throw AISharpenPhotoError.apiError(statusCode: 0, message: err.localizedDescription)
                }
                throw AISharpenPhotoError.noGeminiAPIKey
            }
            try Task.checkCancellation()
            guard let jpeg768 = Self.encodeResizedJPEG(from: sourceImage, maxSide: 768, quality: 0.80) else {
                throw AISharpenPhotoError.invalidImage
            }

            var diagnosticsResult: (params: NASRestoreParamsC, focal: CGPoint, model: String, tokens: Int)?
            var lastError: Error?

            for model in Self.tier2Models {
                try Task.checkCancellation()
                do {
                    let diag = try await requestTier2OpticalDiagnostics(
                        model: model,
                        apiKey: geminiKey,
                        jpegData: jpeg768
                    )
                    diagnosticsResult = (diag.params, diag.focalPoint, model, diag.totalTokens)
                    break
                } catch {
                    lastError = error
                    CameraLogger.warning("AISharpen Tier2 [\(model)] fallback: \(error.localizedDescription)", category: .ai)
                }
            }

            guard let diag = diagnosticsResult else {
                throw lastError ?? tier1Error ?? AISharpenPhotoError.emptyModelResponse
            }

            try Task.checkCancellation()
            guard let restored = NativeAISharpenBridge.opticalRestore(
                original: sourceImage,
                params: diag.params
            ) else {
                throw AISharpenPhotoError.nativeProcessingFailed
            }

            sharpenedBaseCG = restored.image
            metrics = restored.metrics
            focalPoint = diag.focal
            chosenTier = .visionGuidedOptical(model: diag.model)
            usedTokens = diag.tokens
        }

        try Task.checkCancellation()
        guard let baseSharpened = sharpenedBaseCG, let tier = chosenTier else {
            throw AISharpenPhotoError.nativeProcessingFailed
        }

        // Re-apply optional Master Watermark frame onto the sharpened photo so framing matches the preview pixel-for-pixel.
        let finalImage: CGImage = postProcess?(baseSharpened) ?? baseSharpened

        // Pre-decode display & mini-map proxies off the Main Thread (0ms preview stutter!)
        // Also build a guaranteed CGImage proxy <= 1080px for OpticalSharpenRevealView
        // (UIImage.preparingForDisplay() can return an IOSurface UIImage whose `.cgImage` is nil on iOS 17+).
        let revealProxyCG: CGImage = autoreleasepool {
            Self.makeDownsampledCGImage(from: finalImage, maxSide: 1080) ?? finalImage
        }
        let displayUI: UIImage = autoreleasepool {
            CapturedPhotoItem.makeDownsampledDisplayImage(finalImage, maxSide: 1600)
        }
        let miniUI: UIImage = autoreleasepool {
            CapturedPhotoItem.makeDownsampledDisplayImage(finalImage, maxSide: 220)
        }

        // Encode final HEIF/JPEG preserving original EXIF/GPS metadata from rawSourceData
        let encodedData: Data? = autoreleasepool {
            Self.encodeFinalPhoto(finalImage, sourceData: rawSourceData, format: saveFormat)
        }

        let elapsedMs = Int(Date().timeIntervalSince(startTime) * 1000.0)
        CameraLogger.success(
            "AISharpen hoàn tất [\(tier.shortLabel)] · \(elapsedMs)ms · tokens=\(usedTokens) · gain=\(String(format: "%.2fx", metrics.sharpnessGainRatio)) · chromaDrift=\(String(format: "%.4f", metrics.meanChromaDrift)) · cpp=\(String(format: "%.1fms", metrics.elapsedMs))",
            category: .ai
        )

        return AISharpenPhotoResult(
            photoID: photoID,
            sharpenedImage: finalImage,
            sharpenedRevealProxyCGImage: revealProxyCG,
            sharpenedDisplayUIImage: displayUI,
            sharpenedMiniMapUIImage: miniUI,
            encodedData: encodedData,
            focalPoint: focalPoint,
            tier: tier,
            metrics: metrics,
            totalElapsedMs: elapsedMs,
            totalTokens: usedTokens
        )
    }

    // MARK: - Tier 2 Networking (Free-Tier Gemini Vision Optical Diagnostics)

    private struct Tier2DiagnosticsResponse {
        let params: NASRestoreParamsC
        let focalPoint: CGPoint
        let totalTokens: Int
    }

    private func requestTier2OpticalDiagnostics(
        model: String,
        apiKey: String,
        jpegData: Data
    ) async throws -> Tier2DiagnosticsResponse {
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent") else {
            throw AISharpenPhotoError.apiError(statusCode: 0, message: "Invalid model URL")
        }

        let payload: [String: Any] = [
            "contents": [
                [
                    "parts": [
                        ["text": Self.tier2OpticalDiagnosticsPrompt],
                        [
                            "inlineData": [
                                "mimeType": "image/jpeg",
                                "data": jpegData.base64EncodedString()
                            ]
                        ]
                    ]
                ]
            ],
            "generationConfig": [
                "temperature": 0.1,
                "maxOutputTokens": 320,
                "responseMimeType": "application/json",
                "mediaResolution": "MEDIA_RESOLUTION_MEDIUM"
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AISharpenPhotoError.apiError(statusCode: 0, message: "No HTTP response")
        }
        guard (200...299).contains(http.statusCode) else {
            throw AISharpenPhotoError.apiError(statusCode: http.statusCode, message: Self.extractErrorMessage(from: data))
        }

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AISharpenPhotoError.emptyModelResponse
        }

        let totalTokens = (root["usageMetadata"] as? [String: Any])?["totalTokenCount"] as? Int ?? 0
        guard let candidates = root["candidates"] as? [[String: Any]],
              let first = candidates.first,
              let content = first["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else {
            throw AISharpenPhotoError.emptyModelResponse
        }

        let combinedText = parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
        guard let parsed = Self.parseOpticalDiagnosticsJSON(combinedText) else {
            throw AISharpenPhotoError.emptyModelResponse
        }

        return Tier2DiagnosticsResponse(
            params: parsed.params,
            focalPoint: parsed.focalPoint,
            totalTokens: totalTokens
        )
    }

    // MARK: - Defensive JSON & Box Parsing

    public static func parseOpticalDiagnosticsJSON(_ rawText: String) -> (params: NASRestoreParamsC, focalPoint: CGPoint)? {
        let cleaned = extractJSONObjectString(from: rawText)
        guard let jsonData = cleaned.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            return nil
        }

        func floatVal(_ key: String, default defVal: Float, min lo: Float, max hi: Float) -> Float {
            let v: Float
            if let num = dict[key] as? NSNumber {
                v = num.floatValue
            } else if let str = dict[key] as? String, let parsed = Float(str) {
                v = parsed
            } else {
                v = defVal
            }
            guard v.isFinite else { return defVal }
            return Swift.min(hi, Swift.max(lo, v))
        }

        let blurTypeStr = (dict["blur_type"] as? String ?? "soft_lens").lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let blurType: Int32
        switch blurTypeStr {
        case "none": blurType = NASBlurTypeNone
        case "defocus": blurType = NASBlurTypeDefocus
        case "motion": blurType = NASBlurTypeMotion
        case "mixed": blurType = NASBlurTypeMixed
        default: blurType = NASBlurTypeSoftLens
        }

        let blurSeverity = floatVal("blur_severity", default: 0.38, min: 0.0, max: 1.0)
        let defocusRadius = floatVal("defocus_radius_px", default: 0.85, min: 0.0, max: 2.8)
        let motionAngle = floatVal("motion_angle_deg", default: 0.0, min: 0.0, max: 180.0)
        let motionLength = floatVal("motion_length_px", default: 0.0, min: 0.0, max: 7.0)
        let noiseLevel = floatVal("noise_level", default: 0.22, min: 0.0, max: 1.0)
        let detailGain = floatVal("detail_gain", default: 0.56, min: 0.20, max: 0.92)
        let microContrast = floatVal("micro_contrast", default: 0.24, min: 0.0, max: 0.48)

        let skinBoxes = parseNormalizedBoxes(dict["skin_boxes"])
        let focusBoxes = parseNormalizedBoxes(dict["focus_boxes"])
        let hasSkin = (dict["has_skin"] as? Bool) ?? !skinBoxes.isEmpty

        var focalPoint = CGPoint(x: 0.5, y: 0.45)
        if let primary = focusBoxes.first {
            let fx = CGFloat(Swift.min(0.86, Swift.max(0.14, primary.x + primary.w * 0.5)))
            let fy = CGFloat(Swift.min(0.86, Swift.max(0.14, primary.y + primary.h * 0.5)))
            focalPoint = CGPoint(x: fx, y: fy)
        }

        let params = NASRestoreParamsC(
            blurType: blurType,
            blurSeverity: blurSeverity,
            defocusRadiusPx: defocusRadius,
            motionAngleDeg: motionAngle,
            motionLengthPx: motionLength,
            noiseLevel: noiseLevel,
            detailGain: detailGain,
            microContrast: microContrast,
            hasSkin: hasSkin,
            skinBoxes: skinBoxes,
            focusBoxes: focusBoxes
        )
        return (params, focalPoint)
    }

    /// Parses Gemini boxes in either `[ymin, xmin, ymax, xmax]` 0..1000 integer format OR 0..1 float format.
    private static func parseNormalizedBoxes(_ raw: Any?) -> [NASNormBoxC] {
        guard let outer = raw as? [Any] else { return [] }
        var result: [NASNormBoxC] = []
        for entry in outer {
            if result.count >= 4 { break }
            guard let coords = entry as? [Any], coords.count == 4 else { continue }
            let nums: [Float] = coords.compactMap { item in
                if let n = item as? NSNumber { return n.floatValue }
                if let s = item as? String { return Float(s) }
                return nil
            }
            guard nums.count == 4, nums.allSatisfy({ $0.isFinite }) else { continue }

            // Auto-detect 0..1000 vs 0..1 scale per box (live-verified Gemini quirk!)
            let maxVal = nums.max() ?? 0.0
            let scale: Float = maxVal > 1.05 ? (1.0 / 1000.0) : 1.0

            let ymin = Swift.min(1.0, Swift.max(0.0, nums[0] * scale))
            let xmin = Swift.min(1.0, Swift.max(0.0, nums[1] * scale))
            let ymax = Swift.min(1.0, Swift.max(0.0, nums[2] * scale))
            let xmax = Swift.min(1.0, Swift.max(0.0, nums[3] * scale))

            let w = xmax - xmin
            let h = ymax - ymin
            guard w >= 0.015, h >= 0.015 else { continue }
            result.append(NASNormBoxC(x: xmin, y: ymin, w: w, h: h))
        }
        return result
    }

    private static func extractJSONObjectString(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = trimmed.firstIndex(of: "{"),
           let last = trimmed.lastIndex(of: "}"),
           first <= last {
            return String(trimmed[first...last])
        }
        return trimmed
    }

    // MARK: - Helpers

    private static func extractErrorMessage(from data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = json["error"] as? [String: Any],
           let msg = err["message"] as? String {
            return String(msg.prefix(160))
        }
        if let text = String(data: data, encoding: .utf8), !text.isEmpty {
            return String(text.prefix(160))
        }
        return "Unknown API error"
    }

    private static func makeDownsampledCGImage(from cgImage: CGImage, maxSide: Int) -> CGImage? {
        let w = cgImage.width
        let h = cgImage.height
        guard w >= 8, h >= 8 else { return nil }
        let longest = max(w, h)
        if longest <= maxSide { return cgImage }
        let scale = Double(maxSide) / Double(longest)
        let targetW = max(8, Int((Double(w) * scale).rounded()))
        let targetH = max(8, Int((Double(h) * scale).rounded()))
        let cs = NativeAISharpenBridge.preferredRGBColorSpace(for: cgImage)
        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: targetW * 4,
            space: cs,
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        return ctx.makeImage()
    }

    private static func encodeResizedJPEG(from cgImage: CGImage, maxSide: Int, quality: CGFloat) -> Data? {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0 else { return nil }

        let longest = max(w, h)
        let targetW: Int
        let targetH: Int
        if longest > maxSide {
            let scale = Double(maxSide) / Double(longest)
            targetW = max(8, Int((Double(w) * scale).rounded()))
            targetH = max(8, Int((Double(h) * scale).rounded()))
        } else {
            targetW = w
            targetH = h
        }

        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: targetW * 4,
            space: cs,
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        guard let resizedCG = ctx.makeImage() else { return nil }

        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let options: [String: Any] = [
            kCGImageDestinationLossyCompressionQuality as String: quality
        ]
        CGImageDestinationAddImage(dest, resizedCG, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    private static func encodeFinalPhoto(
        _ cgImage: CGImage,
        sourceData: Data?,
        format: PhotoSaveFormat
    ) -> Data? {
        var metadata: [String: Any] = [:]
        if let sourceData,
           !SuperResolutionRAWEngine.isDNGData(sourceData),
           let src = CGImageSourceCreateWithData(sourceData as CFData, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] {
            metadata = props
        }

        metadata[kCGImagePropertyOrientation as String] = 1
        metadata[kCGImagePropertyPixelWidth as String] = cgImage.width
        metadata[kCGImagePropertyPixelHeight as String] = cgImage.height

        var tiff = (metadata[kCGImagePropertyTIFFDictionary as String] as? [String: Any]) ?? [:]
        tiff[kCGImagePropertyTIFFOrientation as String] = 1
        metadata[kCGImagePropertyTIFFDictionary as String] = tiff

        var exif = (metadata[kCGImagePropertyExifDictionary as String] as? [String: Any]) ?? [:]
        exif[kCGImagePropertyExifPixelXDimension as String] = cgImage.width
        exif[kCGImagePropertyExifPixelYDimension as String] = cgImage.height
        metadata[kCGImagePropertyExifDictionary as String] = exif

        metadata[kCGImageDestinationLossyCompressionQuality as String] = 0.96

        let preferredType: UTType = (format == .jpeg) ? .jpeg : .heic
        let outData = NSMutableData()
        if let destination = CGImageDestinationCreateWithData(outData as CFMutableData, preferredType.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(destination, cgImage, metadata as CFDictionary)
            if CGImageDestinationFinalize(destination) {
                return outData as Data
            }
        }
        if preferredType != .jpeg {
            let fallback = NSMutableData()
            if let destination = CGImageDestinationCreateWithData(fallback as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(destination, cgImage, metadata as CFDictionary)
                if CGImageDestinationFinalize(destination) {
                    return fallback as Data
                }
            }
        }
        return nil
    }
}
