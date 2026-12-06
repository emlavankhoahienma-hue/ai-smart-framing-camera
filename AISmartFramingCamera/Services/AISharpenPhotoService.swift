//
//  AISharpenPhotoService.swift
//  AISmartFramingCamera
//
//  Dual-Tier Google Gemini + C++20 Optical Photo Sharpening Service ("Làm nét ảnh").
//
//  Tier 1 (Google Gemini Paid Tier Key):
//    - Primary:  gemini-3.1-flash-lite-image (1K = 1,120 output tokens, fastest & cheapest)
//    - Fallback: gemini-nano-banana-2.1 (flagship image-to-image)
//    - Endpoint: POST /v1beta/interactions (Api-Revision: 2026-05-20, store: false)
//                with automatic /v1beta/models/<model>:generateContent fallback
//    - Fusion:   C++20 nas_fuse_ai_detail_bgra (keeps 100% original 12MP/48MP resolution,
//                Display P3 chrominance, patch-NCC hallucination gate, anti-halo clamp)
//
//  Tier 2 (Google Gemini Free Tier Key — auto-routed with zero wasted 429 retries):
//    - Primary:  gemini-3.5-flash-lite (MEDIA_RESOLUTION_MEDIUM @ 768px, ~1.4s, ~850 tokens, $0)
//    - Fallback: gemini-3.1-flash-lite
//    - Restore:  C++20 nas_optical_restore_bgra (tiled ~18MB peak RAM, directional/disk damped
//                Richardson-Lucy deconvolution, 3-scale adaptive Laplacian, skin protection, anti-halo)
//

import Foundation
import CoreGraphics
import ImageIO
import UIKit
import UniformTypeIdentifiers

public enum AISharpenTier: Sendable, Equatable {
    case nativeImageFusion(model: String)
    case visionGuidedOptical(model: String)

    public var shortLabel: String {
        switch self {
        case .nativeImageFusion(let model): return "Gemini Image (\(model))"
        case .visionGuidedOptical(let model): return "Gemini Optical (\(model))"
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
            return "Chưa có khóa API Google Gemini trong Động cơ AI."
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

    private static let tier1Models = [
        "gemini-3.1-flash-lite-image",
        "gemini-nano-banana-2.1"
    ]
    private static let tier2Models = [
        "gemini-3.5-flash-lite",
        "gemini-3.1-flash-lite"
    ]

    private let session: URLSession
    private let quotaCacheLock = NSLock()
    /// In-memory cache of key hashes that returned HTTP 429 (Free Tier limit: 0) on image-output models.
    /// Avoids repeating a ~400ms 429 probe on every single capture during the session.
    private var imageQuotaZeroByKeyHash: [UInt64: Date] = [:]
    private let quotaCacheTTL: TimeInterval = 600.0

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 14.0
        config.timeoutIntervalForResource = 22.0
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 2
        self.session = URLSession(configuration: config)
    }

    // MARK: - Anti-Waxy Optical Prompts

    private static let tier1ImageSharpenPrompt = """
You are a precision optical lens restoration engineer. Perform subtle, physically faithful optical deblurring and micro-detail recovery on this exact photograph.
STRICT RULES:
1. Preserve the EXACT geometry, composition, framing, facial identity, expression, eye gaze, hands, clothing, and every readable character or number. Never redraw, replace, or invent elements.
2. Preserve the EXACT original colors, white balance, exposure, lighting, shadows, and film tone. Do NOT add HDR glow, saturation boost, or stylized contrast.
3. ANTI-WAXY / ANTI-PLASTIC SKIN: Keep authentic skin pores, natural fine texture, individual hair strands, fabric weave, and natural sensor grain. NEVER airbrush, smooth, beautify, or turn surfaces waxy or painterly.
4. Restore crisp optical acutance ONLY along real in-focus planes (eyes, lashes, hair, architecture, edges, typography). Keep natural optical background bokeh intact — do NOT sharpen out-of-focus backgrounds.
5. Zero ringing halos, zero artificial dark/light edge outlines, zero invented texture. Return only the optically crisper version of this exact photo.
"""

    private static let tier2OpticalDiagnosticsPrompt = """
Optical lens engineer: inspect blur, noise, skin, and focus regions for C++20 deconvolution (zero waxy smoothing or halos).
Boxes=[ymin,xmin,ymax,xmax] in 0..1000 (max 4 each).
Return ONLY valid JSON:
{"blur_type":"none|defocus|motion|soft_lens|mixed","blur_severity":0..1,"defocus_radius_px":0..2.8,"motion_angle_deg":0..180,"motion_length_px":0..7,"noise_level":0..1,"detail_gain":0.25..0.9,"micro_contrast":0.05..0.45,"has_skin":bool,"skin_boxes":[[ymin,xmin,ymax,xmax]],"focus_boxes":[[ymin,xmin,ymax,xmax]]}
Keep skin_boxes tight on human faces/skin; keep focus_boxes on the main in-focus subject; if already crisp set blur_severity<=0.25.
"""

    // MARK: - Public Entrypoint

    /// Runs the full Dual-Tier Gemini + C++20 optical sharpening pipeline on a background thread.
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
        let apiKey = rawAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else {
            throw AISharpenPhotoError.noGeminiAPIKey
        }
        guard NetworkMonitor.shared.checkConnection().isConnected else {
            throw AISharpenPhotoError.offline
        }
        try Task.checkCancellation()

        let keyHash = Self.fnv1a64(apiKey)
        let skipTier1 = isImageQuotaZeroCached(for: keyHash)

        var sharpenedBaseCG: CGImage?
        var metrics = NASMetricsC.zero
        var chosenTier: AISharpenTier?
        var focalPoint = CGPoint(x: 0.5, y: 0.45)
        var usedTokens = 0

        // --- TIER 1: Paid Gemini Image-to-Image + C++20 Full-Res Detail Fusion ---
        if !skipTier1 {
            if let jpeg1024 = Self.encodeResizedJPEG(from: sourceImage, maxSide: 1024, quality: 0.88) {
                let aspectRatio = Self.closestGeminiAspectRatio(width: sourceImage.width, height: sourceImage.height)
                var hitQuotaZero = false

                for model in Self.tier1Models {
                    try Task.checkCancellation()
                    do {
                        let response = try await requestTier1ImageEdit(
                            model: model,
                            apiKey: apiKey,
                            jpegData: jpeg1024,
                            aspectRatio: aspectRatio
                        )
                        try Task.checkCancellation()
                        if let aiCG = Self.decodeCGImage(from: response.imageData),
                           let fused = NativeAISharpenBridge.fuseAIDetail(
                            original: sourceImage,
                            aiEnhanced: aiCG,
                            params: NASFusionParamsC()
                           ) {
                            sharpenedBaseCG = fused.image
                            metrics = fused.metrics
                            chosenTier = .nativeImageFusion(model: model)
                            usedTokens = response.totalTokens
                            break
                        }
                    } catch let err as Tier1ProbeError {
                        switch err {
                        case .freeTierQuotaZero:
                            hitQuotaZero = true
                            markImageQuotaZero(for: keyHash)
                        case .transientFailure(let reason):
                            CameraLogger.warning("AISharpen Tier1 [\(model)] fallback: \(reason)", category: .ai)
                        }
                        if hitQuotaZero {
                            CameraLogger.info("AISharpen: Gemini key is Free Tier (image quota=0); routing directly to Tier-2 Vision+C++20 optical engine.", category: .ai)
                            break
                        }
                    }
                }
            }
        }

        // --- TIER 2: Free-Tier Gemini Vision Optical Diagnostics + C++20 Deconvolution & Multi-Scale Restore ---
        if sharpenedBaseCG == nil {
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
                        apiKey: apiKey,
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
                throw lastError ?? AISharpenPhotoError.emptyModelResponse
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

    // MARK: - Tier 1 Networking (Interactions API + generateContent Fallback)

    private enum Tier1ProbeError: Error {
        case freeTierQuotaZero
        case transientFailure(String)
    }

    private struct Tier1ImageResponse {
        let imageData: Data
        let totalTokens: Int
    }

    private func requestTier1ImageEdit(
        model: String,
        apiKey: String,
        jpegData: Data,
        aspectRatio: String
    ) async throws -> Tier1ImageResponse {
        // Prefer modern Interactions API first (Api-Revision: 2026-05-20)
        do {
            return try await requestTier1ViaInteractions(
                model: model,
                apiKey: apiKey,
                jpegData: jpegData,
                aspectRatio: aspectRatio
            )
        } catch let err as Tier1ProbeError {
            if case .freeTierQuotaZero = err {
                throw err
            }
            // Fallback cleanly to classic generateContent endpoint if interactions rejects schema/route
            return try await requestTier1ViaGenerateContent(
                model: model,
                apiKey: apiKey,
                jpegData: jpegData,
                aspectRatio: aspectRatio
            )
        }
    }

    private func requestTier1ViaInteractions(
        model: String,
        apiKey: String,
        jpegData: Data,
        aspectRatio: String
    ) async throws -> Tier1ImageResponse {
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/interactions") else {
            throw Tier1ProbeError.transientFailure("Invalid interactions URL")
        }

        let payload: [String: Any] = [
            "model": model,
            "store": false,
            "response_modalities": ["image"],
            "response_format": [
                "type": "image",
                "aspect_ratio": aspectRatio,
                "image_size": "1K"
            ],
            "input": [
                [
                    "type": "text",
                    "text": Self.tier1ImageSharpenPrompt
                ],
                [
                    "type": "image",
                    "data": jpegData.base64EncodedString(),
                    "mime_type": "image/jpeg"
                ]
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("2026-05-20", forHTTPHeaderField: "Api-Revision")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw Tier1ProbeError.transientFailure("Non-HTTP response")
        }

        if http.statusCode == 429 {
            let bodyText = String(data: data, encoding: .utf8) ?? ""
            if Self.isFreeTierQuotaZeroError(bodyText) {
                throw Tier1ProbeError.freeTierQuotaZero
            }
            throw Tier1ProbeError.transientFailure("HTTP 429 rate-limited")
        }

        guard (200...299).contains(http.statusCode) else {
            let msg = Self.extractErrorMessage(from: data)
            throw Tier1ProbeError.transientFailure("HTTP \(http.statusCode): \(msg)")
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Tier1ProbeError.transientFailure("Unparseable interactions JSON")
        }

        let tokens = (json["usage"] as? [String: Any])?["total_tokens"] as? Int ?? 0
        if let outputs = json["outputs"] as? [[String: Any]] {
            for output in outputs {
                if (output["type"] as? String)?.lowercased() == "image",
                   let b64 = output["data"] as? String,
                   let imgData = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
                   !imgData.isEmpty {
                    return Tier1ImageResponse(imageData: imgData, totalTokens: tokens)
                }
            }
        }
        throw Tier1ProbeError.transientFailure("No image block in interactions output")
    }

    private func requestTier1ViaGenerateContent(
        model: String,
        apiKey: String,
        jpegData: Data,
        aspectRatio: String
    ) async throws -> Tier1ImageResponse {
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent") else {
            throw Tier1ProbeError.transientFailure("Invalid generateContent URL")
        }

        let payload: [String: Any] = [
            "contents": [
                [
                    "parts": [
                        ["text": Self.tier1ImageSharpenPrompt],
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
                "responseModalities": ["IMAGE"],
                "imageConfig": [
                    "aspectRatio": aspectRatio,
                    "imageSize": "1K"
                ]
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw Tier1ProbeError.transientFailure("Non-HTTP response")
        }

        if http.statusCode == 429 {
            let bodyText = String(data: data, encoding: .utf8) ?? ""
            if Self.isFreeTierQuotaZeroError(bodyText) {
                throw Tier1ProbeError.freeTierQuotaZero
            }
            throw Tier1ProbeError.transientFailure("HTTP 429 rate-limited")
        }

        guard (200...299).contains(http.statusCode) else {
            let msg = Self.extractErrorMessage(from: data)
            throw Tier1ProbeError.transientFailure("HTTP \(http.statusCode): \(msg)")
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Tier1ProbeError.transientFailure("Unparseable generateContent JSON")
        }

        let tokens = (json["usageMetadata"] as? [String: Any])?["totalTokenCount"] as? Int ?? 0
        if let candidates = json["candidates"] as? [[String: Any]] {
            for candidate in candidates {
                if let content = candidate["content"] as? [String: Any],
                   let parts = content["parts"] as? [[String: Any]] {
                    for part in parts {
                        let inlineObj = (part["inlineData"] as? [String: Any]) ?? (part["inline_data"] as? [String: Any])
                        if let b64 = inlineObj?["data"] as? String,
                           let imgData = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
                           !imgData.isEmpty {
                            return Tier1ImageResponse(imageData: imgData, totalTokens: tokens)
                        }
                    }
                }
            }
        }
        throw Tier1ProbeError.transientFailure("No inlineData image in generateContent response")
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

    // MARK: - Quota-Zero Cache & Helpers

    private func isImageQuotaZeroCached(for keyHash: UInt64) -> Bool {
        quotaCacheLock.lock()
        defer { quotaCacheLock.unlock() }
        guard let cachedAt = imageQuotaZeroByKeyHash[keyHash] else { return false }
        if Date().timeIntervalSince(cachedAt) > quotaCacheTTL {
            imageQuotaZeroByKeyHash.removeValue(forKey: keyHash)
            return false
        }
        return true
    }

    private func markImageQuotaZero(for keyHash: UInt64) {
        quotaCacheLock.lock()
        imageQuotaZeroByKeyHash[keyHash] = Date()
        quotaCacheLock.unlock()
    }

    private static func isFreeTierQuotaZeroError(_ body: String) -> Bool {
        let lower = body.lowercased()
        return lower.contains("limit: 0") ||
               lower.contains("free tier") ||
               lower.contains("free_tier") ||
               lower.contains("quota exceeded for metric") ||
               lower.contains("billing")
    }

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

    private static func fnv1a64(_ string: String) -> UInt64 {
        var hash: UInt64 = 14695981039346656037
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return hash
    }

    private static func closestGeminiAspectRatio(width: Int, height: Int) -> String {
        guard width > 0, height > 0 else { return "3:4" }
        let target = Double(width) / Double(height)
        let supported: [(String, Double)] = [
            ("1:1", 1.0),
            ("2:3", 2.0 / 3.0),
            ("3:2", 3.0 / 2.0),
            ("3:4", 3.0 / 4.0),
            ("4:3", 4.0 / 3.0),
            ("4:5", 4.0 / 5.0),
            ("5:4", 5.0 / 4.0),
            ("9:16", 9.0 / 16.0),
            ("16:9", 16.0 / 9.0)
        ]
        var bestLabel = "3:4"
        var bestDiff = Double.greatestFiniteMagnitude
        for (label, ratio) in supported {
            let diff = abs(ratio - target)
            if diff < bestDiff {
                bestDiff = diff
                bestLabel = label
            }
        }
        return bestLabel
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

    private static func decodeCGImage(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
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
