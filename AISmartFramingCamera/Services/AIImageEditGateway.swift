//
//  AIImageEditGateway.swift
//  AISmartFramingCamera
//
//  Unified Multi-Provider Generative Image-to-Image Gateway for Align Studio:
//    1. Pollinations (`POST https://gen.pollinations.ai/v1/images/edits`, verified live OpenAPI JSON spec)
//       - paid_only=false models usable with Free Pollen / Quest credits:
//         * black-forest-labs/flux.1-kontext-pro (surgical editing & restoration)
//         * black-forest-labs/flux.2-klein-4b    (fast & ultra-cheap 0.005 pollen)
//         * microsoft/mai-image-2.7-flash        (fast fallback)
//    2. Google Gemini Paid (`POST /v1beta/interactions` lowercase `["image"]` + `:generateContent` fallback)
//       - gemini-3.1-flash-lite-image -> gemini-nano-banana-2.1 (with 10-min Free-Tier quota=0 key-hash cache)
//    3. OpenRouter (`POST https://openrouter.ai/api/v1/chat/completions` with `modalities: ["image", "text"]`)
//       - google/gemini-3.1-flash-lite-image -> black-forest-labs/flux.1-kontext-pro
//
//  Powers BOTH Generative AI Photo Sharpening AND Darkroom AI Brush Erase / Prompt Edit.
//

import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

public enum AIImageEditTaskKind: Sendable {
    case opticalSharpen
    case brushErase(visionInstruction: String?)
    case brushErasePrefilledRestore(visionInstruction: String?)
    case brushPromptEdit(instruction: String, visionInstruction: String?)
}

public struct AIImageEditResponse: @unchecked Sendable {
    public let image: CGImage
    public let provider: AICloudProvider
    public let modelUsed: String
    public let totalTokens: Int
    public let elapsedMs: Int
}

public enum AIImageEditGatewayError: LocalizedError {
    case noProviderConfigured
    case offline
    case encodingFailed
    case allProvidersFailed(String)
    case alignmentGateRejected(ringNCC: Float)
    case eraseNoOpRejected
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .noProviderConfigured:
            return "Cần thêm khóa Pollinations (miễn phí tại enter.pollinations.ai) hoặc khóa Gemini trả phí trong Động cơ AI."
        case .offline:
            return "Không có kết nối mạng để gọi AI sửa ảnh."
        case .encodingFailed:
            return "Không thể chuẩn bị dữ liệu ảnh để gửi AI."
        case .allProvidersFailed(let reason):
            return reason
        case .alignmentGateRejected(let ncc):
            return "AI trả về vùng ảnh lệch bố cục (NCC=\(String(format: "%.2f", ncc))), giữ nguyên ảnh gốc để bảo vệ ảnh. Hãy thử lại."
        case .eraseNoOpRejected:
            return "AI chưa xóa sạch vật thể trong vùng tô. Hãy tô rộng thêm một chút bao trọn vật thể rồi nhấn Xóa lại."
        case .cancelled:
            return "Đã hủy xử lý AI."
        }
    }
}

public final class AIImageEditGateway: @unchecked Sendable {
    public static let shared = AIImageEditGateway()

    // Live-verified `paid_only: false` image-to-image models on gen.pollinations.ai
    private static let pollinationsBrushModels = [
        "black-forest-labs/flux.1-kontext-pro",
        "microsoft/mai-image-2.7",
        "black-forest-labs/flux.2-klein-4b",
        "microsoft/mai-image-2.7-flash"
    ]
    private static let pollinationsSharpenModels = [
        "black-forest-labs/flux.2-klein-4b",
        "black-forest-labs/flux.1-kontext-pro",
        "microsoft/mai-image-2.7-flash"
    ]

    private static let geminiImageModels = [
        "gemini-3.1-flash-lite-image",
        "gemini-nano-banana-2.1"
    ]

    private static let openRouterImageModels = [
        "google/gemini-3.1-flash-lite-image",
        "black-forest-labs/flux.1-kontext-pro"
    ]

    private let session: URLSession
    private let cacheLock = NSLock()
    /// Caches Gemini API key hashes that returned HTTP 429 (`limit: 0 on Free Tier`) so subsequent photos skip 429 probes.
    private var geminiFreeQuotaZeroByHash: [UInt64: Date] = [:]
    private let quotaCacheTTL: TimeInterval = 600.0

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 24.0
        config.timeoutIntervalForResource = 36.0
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 2
        self.session = URLSession(configuration: config)
    }

    // MARK: - Public Entrypoint

    /// Executes a real generative image-to-image edit across configured providers in priority order:
    /// Pollinations (FLUX Kontext / Klein / MAI 2.7) -> Google Gemini Paid -> OpenRouter.
    public func executeImageEdit(
        cleanImage: CGImage,
        maskGuideImage: CGImage? = nil,
        task: AIImageEditTaskKind,
        preferredWidth: Int? = nil,
        preferredHeight: Int? = nil
    ) async throws -> AIImageEditResponse {
        let start = Date()
        guard NetworkMonitor.shared.checkConnection().isConnected else {
            throw AIImageEditGatewayError.offline
        }
        try Task.checkCancellation()

        let gemini = GeminiService.shared
        let pollinationsKey = gemini.apiKey(for: .pollinations)
        let googleKey = gemini.apiKey(for: .googleGemini)
        let openRouterKey = gemini.apiKey(for: .openRouter)

        guard !pollinationsKey.isEmpty || !googleKey.isEmpty || !openRouterKey.isEmpty else {
            throw AIImageEditGatewayError.noProviderConfigured
        }

        let targetW = preferredWidth ?? min(1024, cleanImage.width)
        let targetH = preferredHeight ?? min(1024, cleanImage.height)
        guard let cleanJPEG = Self.encodeJPEG(cleanImage, maxSide: max(targetW, targetH), quality: 0.90) else {
            throw AIImageEditGatewayError.encodingFailed
        }
        let maskPNG: Data? = maskGuideImage.flatMap { Self.encodePNG($0) }
        let prompt = Self.buildPrompt(for: task, hasMaskGuide: maskPNG != nil)
        let sizeString = Self.pollinationsSizeString(width: targetW, height: targetH)
        let aspectString = Self.closestGeminiAspectRatio(width: cleanImage.width, height: cleanImage.height)

        var failures: [String] = []

        // 1. POLLINATIONS (FLUX.1 Kontext Pro / MAI Image 2.7 / FLUX.2 Klein 4B / MAI 2.7 Flash — Free Pollen eligible!)
        if !pollinationsKey.isEmpty {
            let models: [String]
            switch task {
            case .opticalSharpen:
                models = Self.pollinationsSharpenModels
            case .brushErase, .brushErasePrefilledRestore, .brushPromptEdit:
                models = Self.pollinationsBrushModels
            }
            for model in models {
                try Task.checkCancellation()
                do {
                    let result = try await callPollinationsImageEdit(
                        model: model,
                        apiKey: pollinationsKey,
                        prompt: prompt,
                        cleanJPEG: cleanJPEG,
                        maskPNG: maskPNG,
                        sizeString: sizeString
                    )
                    if let cg = Self.decodeCGImage(from: result.imageData) {
                        let ms = Int(Date().timeIntervalSince(start) * 1000.0)
                        return AIImageEditResponse(
                            image: cg,
                            provider: .pollinations,
                            modelUsed: model,
                            totalTokens: result.totalTokens,
                            elapsedMs: ms
                        )
                    }
                } catch let err as ProviderAttemptError {
                    failures.append("Pollinations[\(model)]: \(err.message)")
                    CameraLogger.warning("AIImageEditGateway Pollinations[\(model)] fallback: \(err.message)", category: .ai)
                    if err.stopProvider { break }
                } catch {
                    if error is CancellationError { throw AIImageEditGatewayError.cancelled }
                    failures.append("Pollinations[\(model)]: \(error.localizedDescription)")
                }
            }
        }

        // 2. GOOGLE GEMINI PAID (gemini-3.1-flash-lite-image -> gemini-nano-banana-2.1)
        if !googleKey.isEmpty {
            let hash = Self.fnv1a64(googleKey)
            if !isGeminiFreeQuotaZeroCached(for: hash) {
                for model in Self.geminiImageModels {
                    try Task.checkCancellation()
                    do {
                        let result = try await callGeminiImageEdit(
                            model: model,
                            apiKey: googleKey,
                            prompt: prompt,
                            cleanJPEG: cleanJPEG,
                            maskPNG: maskPNG,
                            aspectRatio: aspectString
                        )
                        if let cg = Self.decodeCGImage(from: result.imageData) {
                            let ms = Int(Date().timeIntervalSince(start) * 1000.0)
                            return AIImageEditResponse(
                                image: cg,
                                provider: .googleGemini,
                                modelUsed: model,
                                totalTokens: result.totalTokens,
                                elapsedMs: ms
                            )
                        }
                    } catch let err as ProviderAttemptError {
                        if err.isFreeTierQuotaZero {
                            markGeminiFreeQuotaZero(for: hash)
                            failures.append("Gemini Free Tier khóa xuất ảnh (limit: 0)")
                            break
                        }
                        failures.append("Gemini[\(model)]: \(err.message)")
                        CameraLogger.warning("AIImageEditGateway Gemini[\(model)] fallback: \(err.message)", category: .ai)
                    } catch {
                        if error is CancellationError { throw AIImageEditGatewayError.cancelled }
                        failures.append("Gemini[\(model)]: \(error.localizedDescription)")
                    }
                }
            } else {
                failures.append("Gemini Free Tier khóa xuất ảnh (limit: 0)")
            }
        }

        // 3. OPENROUTER (Image-Output Multimodal)
        if !openRouterKey.isEmpty {
            for model in Self.openRouterImageModels {
                try Task.checkCancellation()
                do {
                    let result = try await callOpenRouterImageEdit(
                        model: model,
                        apiKey: openRouterKey,
                        prompt: prompt,
                        cleanJPEG: cleanJPEG,
                        maskPNG: maskPNG
                    )
                    if let cg = Self.decodeCGImage(from: result.imageData) {
                        let ms = Int(Date().timeIntervalSince(start) * 1000.0)
                        return AIImageEditResponse(
                            image: cg,
                            provider: .openRouter,
                            modelUsed: model,
                            totalTokens: result.totalTokens,
                            elapsedMs: ms
                        )
                    }
                } catch let err as ProviderAttemptError {
                    failures.append("OpenRouter[\(model)]: \(err.message)")
                    CameraLogger.warning("AIImageEditGateway OpenRouter[\(model)] fallback: \(err.message)", category: .ai)
                    if err.stopProvider { break }
                } catch {
                    if error is CancellationError { throw AIImageEditGatewayError.cancelled }
                    failures.append("OpenRouter[\(model)]: \(error.localizedDescription)")
                }
            }
        }

        let summary = failures.isEmpty
            ? "Không có động cơ AI tạo ảnh khả dụng."
            : failures.joined(separator: " · ")
        throw AIImageEditGatewayError.allProvidersFailed(summary)
    }

    // MARK: - Stage 1: Fast Vision Semantic Mask Grounding (~1.2s Free Tier)

    /// Inspects a compact translucent-red highlighted crop (`redOverlayGuide`) with a fast Vision LLM
    /// (Gemini 3.5 Flash-Lite Free Tier -> Pollinations GPT-5.4-Nano -> OpenRouter) and produces
    /// ONE laser-focused plain-English instruction naming the exact object(s) & surrounding background.
    /// This solves the fundamental limitation of instruction-based editors (`FLUX.1 Kontext Pro`, etc.)
    /// that ignore disconnected separate black-and-white mask PNGs.
    public func describeMaskedEditInstruction(
        redOverlayGuide: CGImage,
        userPrompt: String?
    ) async -> String? {
        guard NetworkMonitor.shared.checkConnection().isConnected else { return nil }
        guard !Task.isCancelled else { return nil }
        guard let guideJPEG = Self.encodeJPEG(redOverlayGuide, maxSide: 384, quality: 0.78) else {
            return nil
        }

        let cleanUserPrompt = (userPrompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let visionPrompt: String
        if cleanUserPrompt.isEmpty {
            visionPrompt = """
Look at the object(s) highlighted inside the translucent red mask with a bright red outline in this cropped photograph.
Write ONE concise, specific English editing instruction for an image editing AI (FLUX Kontext) to COMPLETELY REMOVE everything inside the red highlighted area and seamlessly fill the space with the natural surrounding background.
RULES:
- Explicitly name the exact object(s) inside the red area (color, shape, location).
- Explicitly describe the exact surrounding background surface, wall/floor/sky color, edges, and lighting that should replace it.
- Explicitly state to keep the surrounding unmasked objects and rest of the photo unchanged.
- NEVER mention any red mask, red highlight, or red outline in your output (the editing AI receives the clean photo without the red highlight).
Output ONLY 1-2 short English sentences (max 45 words).
"""
        } else {
            visionPrompt = """
In this cropped photograph, the user brushed the area highlighted in translucent red with a bright red outline and wrote this editing request (may be Vietnamese or English): "\(cleanUserPrompt)".
Translate and ground this request into ONE concise, specific English editing instruction for an image editing AI (FLUX Kontext) that names the exact highlighted object/region and describes the exact photorealistic change requested while keeping everything outside untouched.
RULES:
- NEVER mention any red mask, red highlight, or red outline in your output (the editing AI receives the clean photo without the red highlight).
- Preserve exact lighting, shadows, and camera framing outside the edited subject.
Output ONLY 1-2 short English sentences (max 48 words).
"""
        }

        let gemini = GeminiService.shared
        let googleKey = gemini.apiKey(for: .googleGemini)
        let pollinationsKey = gemini.apiKey(for: .pollinations)
        let openRouterKey = gemini.apiKey(for: .openRouter)
        let b64 = guideJPEG.base64EncodedString()

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 8.0
        cfg.timeoutIntervalForResource = 11.0
        cfg.waitsForConnectivity = false
        let visionSession = URLSession(configuration: cfg)
        defer { visionSession.finishTasksAndInvalidate() }

        // 1. Google Gemini Free Tier (`gemini-3.5-flash-lite` -> `gemini-3.1-flash-lite`) — ~1.2s, $0.00!
        if !googleKey.isEmpty {
            for model in ["gemini-3.5-flash-lite", "gemini-3.1-flash-lite"] {
                if Task.isCancelled { return nil }
                if let text = await Self.callGeminiVisionDescribe(
                    model: model,
                    apiKey: googleKey,
                    prompt: visionPrompt,
                    jpegBase64: b64,
                    session: visionSession
                ) {
                    return text
                }
            }
        }

        // 2. Pollinations OpenAI-Compatible Vision (`openai/gpt-5.4-nano` -> `openai/gpt-5-nano`)
        if !pollinationsKey.isEmpty {
            for model in ["openai/gpt-5.4-nano", "openai/gpt-5-nano"] {
                if Task.isCancelled { return nil }
                if let text = await Self.callOpenAICompatibleVisionDescribe(
                    endpoint: "https://gen.pollinations.ai/v1/chat/completions",
                    model: model,
                    apiKey: pollinationsKey,
                    prompt: visionPrompt,
                    jpegBase64: b64,
                    session: visionSession
                ) {
                    return text
                }
            }
        }

        // 3. OpenRouter Vision Fallback
        if !openRouterKey.isEmpty {
            for model in ["google/gemini-2.5-flash", "openai/gpt-4o-mini"] {
                if Task.isCancelled { return nil }
                if let text = await Self.callOpenAICompatibleVisionDescribe(
                    endpoint: "https://openrouter.ai/api/v1/chat/completions",
                    model: model,
                    apiKey: openRouterKey,
                    prompt: visionPrompt,
                    jpegBase64: b64,
                    session: visionSession
                ) {
                    return text
                }
            }
        }

        return nil
    }

    private static func callGeminiVisionDescribe(
        model: String,
        apiKey: String,
        prompt: String,
        jpegBase64: String,
        session: URLSession
    ) async -> String? {
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent") else {
            return nil
        }
        let payload: [String: Any] = [
            "contents": [[
                "parts": [
                    ["text": prompt],
                    ["inlineData": ["mimeType": "image/jpeg", "data": jpegBase64]]
                ]
            ]],
            "generationConfig": [
                "temperature": 0.12,
                "maxOutputTokens": 96,
                "mediaResolution": "MEDIA_RESOLUTION_LOW"
            ]
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        req.httpBody = body
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let candidates = root["candidates"] as? [[String: Any]],
                  let content = candidates.first?["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]] else { return nil }
            let raw = parts.compactMap { $0["text"] as? String }.joined(separator: " ")
            return sanitizeVisionInstruction(raw)
        } catch {
            return nil
        }
    }

    private static func callOpenAICompatibleVisionDescribe(
        endpoint: String,
        model: String,
        apiKey: String,
        prompt: String,
        jpegBase64: String,
        session: URLSession
    ) async -> String? {
        guard let url = URL(string: endpoint) else { return nil }
        let payload: [String: Any] = [
            "model": model,
            "temperature": 0.12,
            "max_tokens": 96,
            "messages": [[
                "role": "user",
                "content": [
                    ["type": "text", "text": prompt],
                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(jpegBase64)"]]
                ]
            ]]
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = body
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = root["choices"] as? [[String: Any]],
                  let msg = choices.first?["message"] as? [String: Any],
                  let raw = msg["content"] as? String else { return nil }
            return sanitizeVisionInstruction(raw)
        } catch {
            return nil
        }
    }

    private static func sanitizeVisionInstruction(_ raw: String) -> String? {
        var cleaned = raw
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'`")))
        while cleaned.contains("  ") {
            cleaned = cleaned.replacingOccurrences(of: "  ", with: " ")
        }
        guard cleaned.count >= 12 else { return nil }
        return String(cleaned.prefix(340))
    }

    // MARK: - Anti-Waxy & Surgical Prompts

    private static func buildPrompt(for task: AIImageEditTaskKind, hasMaskGuide: Bool) -> String {
        switch task {
        case .opticalSharpen:
            return """
You are a precision optical lens restoration engineer. Perform physically faithful optical deblurring and natural micro-detail recovery on this exact photograph.
STRICT RULES:
1. Preserve EXACT geometry, camera framing, facial identity, expression, eye gaze, hands, clothing, and every readable character or number. Never redraw, replace, or invent subjects.
2. Preserve EXACT original colors, white balance, exposure, lighting, shadows, and film tone. Zero HDR glow or stylized contrast.
3. ANTI-WAXY SKIN: Keep authentic skin pores, fine hair strands, fabric weave, and natural sensor grain. NEVER airbrush, smooth, or turn surfaces waxy/plastic.
4. Restore crisp optical acutance ONLY on real in-focus planes. Keep natural background bokeh intact.
5. Zero ringing halos, zero artificial outlines. Output only the optically sharper version of this exact photograph.
"""

        case .brushErase(let visionInstruction):
            if let vi = visionInstruction?.trimmingCharacters(in: .whitespacesAndNewlines), !vi.isEmpty {
                return """
\(vi)
STRICT PHOTOGRAPHIC RULES:
1. COMPLETELY remove the specified object(s) so ZERO trace, remnant, ghost silhouette, or cast shadow of the removed object remains.
2. Reconstruct the natural background behind the removed object seamlessly with matching ambient lighting, clean continuous structural edges, perspective, bokeh, and natural camera sensor grain.
3. Keep every other object, color, exposure, and the exact camera framing 100% pixel-identical without shifting, zooming, or cropping.
4. Do NOT add any new object into the cleared area.
"""
            }
            let maskNote = hasMaskGuide
                ? "Image 1 is the source photograph crop. Image 2 shows the exact region to remove highlighted in red."
                : "Remove the distracting foreground object cleanly."
            return """
Surgical photographic object removal (clean inpainting). \(maskNote)
STRICT RULES:
1. Completely erase and remove everything inside the target area with ZERO remaining fragments or shadows.
2. Reconstruct the natural background behind the removed object seamlessly — matching exact ambient lighting, perspective lines, wall/ground textures, bokeh, and natural camera grain.
3. Preserve 100% of every other pixel, color, exposure, and geometric position without shifting, zooming, or cropping the frame.
4. Do NOT invent new distracting objects in the erased area.
"""

        case .brushErasePrefilledRestore(let visionInstruction):
            let contextLine: String
            if let vi = visionInstruction?.trimmingCharacters(in: .whitespacesAndNewlines), !vi.isEmpty {
                contextLine = "Removal goal: \(vi)"
            } else {
                contextLine = "An unwanted foreground object has been erased and temporarily filled with a soft smooth gradient."
            }
            return """
Seamless photographic background texture restoration after object removal.
\(contextLine)
In this photograph, the unwanted object has already been roughly erased into a soft, blurry, smudged patch.
STRICT RULES:
1. Restore sharp, authentic photographic surface texture, clean continuous structural edges, matching lighting, natural shadows, and real camera grain across ONLY the soft smudged/blurred patch so it blends invisibly with the surrounding background.
2. CRITICAL: Do NOT re-draw, invent, or bring back any removed object into the cleared area — keep it completely clean empty background.
3. Preserve 100% of all crisp unedited surroundings in exact original alignment without shifting, zooming, cropping, or changing colors.
"""

        case .brushPromptEdit(let rawInstruction, let visionInstruction):
            let cleanInstruction = rawInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
            if let vi = visionInstruction?.trimmingCharacters(in: .whitespacesAndNewlines), !vi.isEmpty {
                return """
\(vi)
STRICT PHOTOGRAPHIC RULES:
1. Execute the requested edit accurately and photorealistically on ONLY the specified subject/region.
2. Match the exact ambient lighting direction, shadows, color temperature, lens depth-of-field, and natural sensor grain of the photograph so the edit blends seamlessly.
3. Preserve 100% of all surrounding objects, faces, background, and exact camera framing without shifting, zooming, cropping, or recoloring untouched areas.
4. Keep authentic photographic realism — zero waxy AI smoothing, zero artificial outlines.
"""
            }
            let maskNote = hasMaskGuide
                ? "Image 1 is the source photograph crop. Image 2 highlights the exact target region in translucent red — apply the edit ONLY there and remove all red highlight in the output."
                : "Apply the edit locally without altering the rest of the frame."
            return """
Surgical local photographic edit. \(maskNote)
USER INSTRUCTION: "\(cleanInstruction)"
STRICT RULES:
1. Execute the user's instruction accurately and photorealistically strictly on the target region.
2. Match the exact ambient lighting direction, shadows, color temperature, lens depth-of-field, and natural sensor grain so the edit blends seamlessly.
3. Preserve 100% of the unedited surroundings in exact original alignment — do NOT shift, zoom, re-crop, recolor, or alter untouched regions.
4. Keep authentic photographic realism — zero waxy AI smoothing, zero cartoon outlines.
"""
        }
    }

    // MARK: - Provider 1: Pollinations (`POST /v1/images/edits`, OpenAPI-Verified JSON)

    private struct RawImageCallResult {
        let imageData: Data
        let totalTokens: Int
    }

    private struct ProviderAttemptError: Error {
        let message: String
        let stopProvider: Bool
        let isFreeTierQuotaZero: Bool

        init(_ message: String, stopProvider: Bool = false, isFreeTierQuotaZero: Bool = false) {
            self.message = message
            self.stopProvider = stopProvider
            self.isFreeTierQuotaZero = isFreeTierQuotaZero
        }
    }

    private func callPollinationsImageEdit(
        model: String,
        apiKey: String,
        prompt: String,
        cleanJPEG: Data,
        maskPNG: Data?,
        sizeString: String
    ) async throws -> RawImageCallResult {
        guard let url = URL(string: "https://gen.pollinations.ai/v1/images/edits") else {
            throw ProviderAttemptError("Invalid Pollinations URL", stopProvider: true)
        }

        var imageEntries: [[String: String]] = [
            ["image_url": "data:image/jpeg;base64,\(cleanJPEG.base64EncodedString())"]
        ]
        if let maskPNG {
            imageEntries.append(["image_url": "data:image/png;base64,\(maskPNG.base64EncodedString())"])
        }

        let payload: [String: Any] = [
            "model": model,
            "prompt": prompt,
            "image": imageEntries,
            "size": sizeString,
            "quality": "high",
            "response_format": "b64_json",
            "n": 1
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderAttemptError("No HTTP response")
        }

        if http.statusCode == 401 || http.statusCode == 403 {
            throw ProviderAttemptError("Khóa Pollinations không hợp lệ (HTTP \(http.statusCode))", stopProvider: true)
        }
        if http.statusCode == 402 {
            throw ProviderAttemptError("Hết điểm Pollen (HTTP 402)", stopProvider: true)
        }
        guard (200...299).contains(http.statusCode) else {
            throw ProviderAttemptError("HTTP \(http.statusCode): \(Self.extractErrorMessage(from: data))")
        }

        // OpenAI-compatible response: { "data": [ { "b64_json": "...", "url": "..." } ] }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let items = json["data"] as? [[String: Any]],
           let first = items.first {
            if let b64 = first["b64_json"] as? String,
               let imgData = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
               !imgData.isEmpty {
                return RawImageCallResult(imageData: imgData, totalTokens: 0)
            }
            if let urlStr = first["url"] as? String, let mediaURL = URL(string: urlStr) {
                let (fetched, fetchedResp) = try await session.data(from: mediaURL)
                if let fHttp = fetchedResp as? HTTPURLResponse, (200...299).contains(fHttp.statusCode), !fetched.isEmpty {
                    return RawImageCallResult(imageData: fetched, totalTokens: 0)
                }
            }
        }

        // Fallback if backend returned raw PNG/JPEG/WebP bytes directly
        if Self.looksLikeImageBytes(data) {
            return RawImageCallResult(imageData: data, totalTokens: 0)
        }
        throw ProviderAttemptError("Phản hồi không chứa ảnh hợp lệ")
    }

    // MARK: - Provider 2: Google Gemini Paid (`/v1beta/interactions` + `:generateContent` Fallback)

    private func callGeminiImageEdit(
        model: String,
        apiKey: String,
        prompt: String,
        cleanJPEG: Data,
        maskPNG: Data?,
        aspectRatio: String
    ) async throws -> RawImageCallResult {
        do {
            return try await callGeminiViaInteractions(
                model: model,
                apiKey: apiKey,
                prompt: prompt,
                cleanJPEG: cleanJPEG,
                maskPNG: maskPNG,
                aspectRatio: aspectRatio
            )
        } catch let err as ProviderAttemptError {
            if err.isFreeTierQuotaZero { throw err }
            return try await callGeminiViaGenerateContent(
                model: model,
                apiKey: apiKey,
                prompt: prompt,
                cleanJPEG: cleanJPEG,
                maskPNG: maskPNG,
                aspectRatio: aspectRatio
            )
        }
    }

    private func callGeminiViaInteractions(
        model: String,
        apiKey: String,
        prompt: String,
        cleanJPEG: Data,
        maskPNG: Data?,
        aspectRatio: String
    ) async throws -> RawImageCallResult {
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/interactions") else {
            throw ProviderAttemptError("Invalid interactions URL")
        }

        var inputParts: [[String: Any]] = [
            ["type": "text", "text": prompt],
            ["type": "image", "data": cleanJPEG.base64EncodedString(), "mime_type": "image/jpeg"]
        ]
        if let maskPNG {
            inputParts.append(["type": "image", "data": maskPNG.base64EncodedString(), "mime_type": "image/png"])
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
            "input": inputParts
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("2026-05-20", forHTTPHeaderField: "Api-Revision")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderAttemptError("No HTTP response")
        }
        if http.statusCode == 429 {
            let body = String(data: data, encoding: .utf8) ?? ""
            if Self.isGeminiFreeTierQuotaZero(body) {
                throw ProviderAttemptError("Gemini Free Tier limit: 0", stopProvider: true, isFreeTierQuotaZero: true)
            }
            throw ProviderAttemptError("HTTP 429 rate-limited")
        }
        guard (200...299).contains(http.statusCode) else {
            throw ProviderAttemptError("HTTP \(http.statusCode): \(Self.extractErrorMessage(from: data))")
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProviderAttemptError("Invalid interactions JSON")
        }
        let tokens = (json["usage"] as? [String: Any])?["total_tokens"] as? Int ?? 0
        if let outputs = json["outputs"] as? [[String: Any]] {
            for output in outputs {
                if (output["type"] as? String)?.lowercased() == "image",
                   let b64 = output["data"] as? String,
                   let imgData = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
                   !imgData.isEmpty {
                    return RawImageCallResult(imageData: imgData, totalTokens: tokens)
                }
            }
        }
        throw ProviderAttemptError("Không có dữ liệu ảnh từ Gemini interactions")
    }

    private func callGeminiViaGenerateContent(
        model: String,
        apiKey: String,
        prompt: String,
        cleanJPEG: Data,
        maskPNG: Data?,
        aspectRatio: String
    ) async throws -> RawImageCallResult {
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent") else {
            throw ProviderAttemptError("Invalid generateContent URL")
        }

        var parts: [[String: Any]] = [
            ["text": prompt],
            ["inlineData": ["mimeType": "image/jpeg", "data": cleanJPEG.base64EncodedString()]]
        ]
        if let maskPNG {
            parts.append(["inlineData": ["mimeType": "image/png", "data": maskPNG.base64EncodedString()]])
        }

        let payload: [String: Any] = [
            "contents": [["parts": parts]],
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
            throw ProviderAttemptError("No HTTP response")
        }
        if http.statusCode == 429 {
            let body = String(data: data, encoding: .utf8) ?? ""
            if Self.isGeminiFreeTierQuotaZero(body) {
                throw ProviderAttemptError("Gemini Free Tier limit: 0", stopProvider: true, isFreeTierQuotaZero: true)
            }
            throw ProviderAttemptError("HTTP 429 rate-limited")
        }
        guard (200...299).contains(http.statusCode) else {
            throw ProviderAttemptError("HTTP \(http.statusCode): \(Self.extractErrorMessage(from: data))")
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProviderAttemptError("Invalid generateContent JSON")
        }
        let tokens = (json["usageMetadata"] as? [String: Any])?["totalTokenCount"] as? Int ?? 0
        if let candidates = json["candidates"] as? [[String: Any]] {
            for c in candidates {
                if let content = c["content"] as? [String: Any],
                   let pList = content["parts"] as? [[String: Any]] {
                    for part in pList {
                        let inlineObj = (part["inlineData"] as? [String: Any]) ?? (part["inline_data"] as? [String: Any])
                        if let b64 = inlineObj?["data"] as? String,
                           let imgData = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
                           !imgData.isEmpty {
                            return RawImageCallResult(imageData: imgData, totalTokens: tokens)
                        }
                    }
                }
            }
        }
        throw ProviderAttemptError("Không có inlineData ảnh từ Gemini")
    }

    // MARK: - Provider 3: OpenRouter Multimodal Image Output

    private func callOpenRouterImageEdit(
        model: String,
        apiKey: String,
        prompt: String,
        cleanJPEG: Data,
        maskPNG: Data?
    ) async throws -> RawImageCallResult {
        guard let url = URL(string: "https://openrouter.ai/api/v1/chat/completions") else {
            throw ProviderAttemptError("Invalid OpenRouter URL", stopProvider: true)
        }

        var contentArr: [[String: Any]] = [
            ["type": "text", "text": prompt],
            ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(cleanJPEG.base64EncodedString())"]]
        ]
        if let maskPNG {
            contentArr.append(["type": "image_url", "image_url": ["url": "data:image/png;base64,\(maskPNG.base64EncodedString())"]])
        }

        let payload: [String: Any] = [
            "model": model,
            "modalities": ["image", "text"],
            "messages": [
                ["role": "user", "content": contentArr]
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("Align Studio iOS", forHTTPHeaderField: "X-Title")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderAttemptError("No HTTP response")
        }
        if http.statusCode == 401 || http.statusCode == 402 {
            throw ProviderAttemptError("OpenRouter HTTP \(http.statusCode)", stopProvider: true)
        }
        guard (200...299).contains(http.statusCode) else {
            throw ProviderAttemptError("HTTP \(http.statusCode): \(Self.extractErrorMessage(from: data))")
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProviderAttemptError("Invalid OpenRouter JSON")
        }
        let tokens = (json["usage"] as? [String: Any])?["total_tokens"] as? Int ?? 0
        if let choices = json["choices"] as? [[String: Any]],
           let msg = choices.first?["message"] as? [String: Any] {
            if let images = msg["images"] as? [[String: Any]] {
                for item in images {
                    if let urlStr = (item["image_url"] as? [String: Any])?["url"] as? String ?? (item["url"] as? String),
                       let imgData = try await Self.extractDataURIOrFetch(urlStr, session: session) {
                        return RawImageCallResult(imageData: imgData, totalTokens: tokens)
                    }
                }
            }
            if let parts = msg["content"] as? [[String: Any]] {
                for part in parts {
                    if let urlStr = (part["image_url"] as? [String: Any])?["url"] as? String,
                       let imgData = try await Self.extractDataURIOrFetch(urlStr, session: session) {
                        return RawImageCallResult(imageData: imgData, totalTokens: tokens)
                    }
                }
            }
        }
        throw ProviderAttemptError("Không có dữ liệu ảnh từ OpenRouter")
    }

    // MARK: - Utilities

    private static func extractDataURIOrFetch(_ str: String, session: URLSession) async throws -> Data? {
        if str.hasPrefix("data:"), let comma = str.firstIndex(of: ",") {
            let b64 = String(str[str.index(after: comma)...])
            return Data(base64Encoded: b64, options: .ignoreUnknownCharacters)
        }
        if let url = URL(string: str) {
            let (d, resp) = try await session.data(from: url)
            if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode), !d.isEmpty {
                return d
            }
        }
        return nil
    }

    private func isGeminiFreeQuotaZeroCached(for hash: UInt64) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let ts = geminiFreeQuotaZeroByHash[hash] else { return false }
        if Date().timeIntervalSince(ts) > quotaCacheTTL {
            geminiFreeQuotaZeroByHash.removeValue(forKey: hash)
            return false
        }
        return true
    }

    private func markGeminiFreeQuotaZero(for hash: UInt64) {
        cacheLock.lock()
        geminiFreeQuotaZeroByHash[hash] = Date()
        cacheLock.unlock()
    }

    private static func isGeminiFreeTierQuotaZero(_ body: String) -> Bool {
        let lower = body.lowercased()
        return lower.contains("limit: 0") ||
               lower.contains("free tier") ||
               lower.contains("free_tier") ||
               lower.contains("quota exceeded for metric") ||
               lower.contains("billing")
    }

    private static func fnv1a64(_ str: String) -> UInt64 {
        var h: UInt64 = 14695981039346656037
        for b in str.utf8 {
            h ^= UInt64(b)
            h = h &* 1099511628211
        }
        return h
    }

    private static func pollinationsSizeString(width: Int, height: Int) -> String {
        let snap: (Int) -> Int = { v in
            let r = Int((Double(v) / 64.0).rounded()) * 64
            return min(1024, max(384, r))
        }
        return "\(snap(width))x\(snap(height))"
    }

    private static func closestGeminiAspectRatio(width: Int, height: Int) -> String {
        guard width > 0, height > 0 else { return "3:4" }
        let target = Double(width) / Double(height)
        let supported: [(String, Double)] = [
            ("1:1", 1.0), ("2:3", 2.0 / 3.0), ("3:2", 3.0 / 2.0),
            ("3:4", 3.0 / 4.0), ("4:3", 4.0 / 3.0), ("4:5", 4.0 / 5.0),
            ("5:4", 5.0 / 4.0), ("9:16", 9.0 / 16.0), ("16:9", 16.0 / 9.0)
        ]
        var best = "3:4"
        var bestDiff = Double.greatestFiniteMagnitude
        for (lbl, r) in supported {
            let d = abs(r - target)
            if d < bestDiff {
                bestDiff = d
                best = lbl
            }
        }
        return best
    }

    private static func encodeJPEG(_ cgImage: CGImage, maxSide: Int, quality: CGFloat) -> Data? {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0 else { return nil }
        let longest = max(w, h)
        let tw: Int
        let th: Int
        if longest > maxSide {
            let scale = Double(maxSide) / Double(longest)
            tw = max(8, Int((Double(w) * scale).rounded()))
            th = max(8, Int((Double(h) * scale).rounded()))
        } else {
            tw = w
            th = h
        }
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: tw,
            height: th,
            bitsPerComponent: 8,
            bytesPerRow: tw * 4,
            space: cs,
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: tw, height: th))
        guard let resized = ctx.makeImage() else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let opts: [String: Any] = [kCGImageDestinationLossyCompressionQuality as String: quality]
        CGImageDestinationAddImage(dest, resized, opts as CFDictionary)
        return CGImageDestinationFinalize(dest) ? (out as Data) : nil
    }

    private static func encodePNG(_ cgImage: CGImage) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        return CGImageDestinationFinalize(dest) ? (out as Data) : nil
    }

    private static func decodeCGImage(from data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    private static func looksLikeImageBytes(_ data: Data) -> Bool {
        guard data.count >= 12 else { return false }
        let bytes = [UInt8](data.prefix(12))
        if bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 { return true } // PNG
        if bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF { return true } // JPEG
        if bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 { return true } // RIFF/WebP
        return false
    }

    private static func extractErrorMessage(from data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let err = json["error"] as? [String: Any], let msg = err["message"] as? String {
                return String(msg.prefix(160))
            }
            if let msg = json["message"] as? String {
                return String(msg.prefix(160))
            }
        }
        if let txt = String(data: data, encoding: .utf8), !txt.isEmpty {
            return String(txt.prefix(160))
        }
        return "Lỗi API không xác định"
    }
}
