//
//  AIComposeV2CloudAdvisor.swift
//  AISmartFramingCamera
//
//  Dedicated Cloud AI Compose 2 (Beta) vision advisor — 100% isolated from AI Compose 1 / GeminiService.
//  Reads existing user-configured provider, activeModelID, and API key from `GeminiService.shared`
//  without modifying `GeminiService.swift`. Supports all 31 CompositionGuideline IDs, user-locked
//  Main Subject priority, 1.0x–5.0x zoom recommendation, and crisp Vietnamese coaching output.
//

import Foundation
import CoreGraphics
#if canImport(QuartzCore)
import QuartzCore
#endif

public final class AIComposeV2CloudAdvisor: @unchecked Sendable {
    public static let shared = AIComposeV2CloudAdvisor()

    private let session: URLSession

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8.5
        config.timeoutIntervalForResource = 11.0
        self.session = URLSession(configuration: config)
    }

    /// Requests a V2 guided composition plan from the user's configured Cloud Vision provider.
    /// Returns `nil` cleanly on any network, quota, or parse issue so caller falls back seamlessly to on-device AI Compose 2.
    public func analyze(
        cgImage: CGImage,
        currentZoom: CGFloat,
        maxZoom: CGFloat,
        lockedMainSubjectRect: CGRect?,
        preferredGuideline: CompositionGuideline?
    ) async -> AIComposeV2Result? {
        let gemini = GeminiService.shared
        guard gemini.hasAPIKey else { return nil }
        let apiKey = gemini.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else { return nil }

        let provider = gemini.selectedProvider
        let modelID = gemini.activeModelID.trimmingCharacters(in: .whitespacesAndNewlines)
        let customEndpoint = gemini.customEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let startTime = Self.monotonicTime()

        guard let jpegData = GeminiService.prepareImageForAnalysis(
            cgImage,
            maxDimension: 1024,
            compressionQuality: 0.84
        ) else {
            return nil
        }

        let base64 = jpegData.base64EncodedString()
        let prompt = buildPrompt(
            currentZoom: currentZoom,
            maxZoom: min(5.0, maxZoom),
            lockedMainSubjectRect: lockedMainSubjectRect,
            preferredGuideline: preferredGuideline
        )

        guard let request = buildURLRequest(
            provider: provider,
            modelID: modelID,
            apiKey: apiKey,
            customEndpoint: customEndpoint,
            base64JPEG: base64,
            prompt: prompt
        ) else {
            return nil
        }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            guard let rawText = extractResponseText(from: data, provider: provider),
                  let parsed = parseCloudJSON(
                      rawText: rawText,
                      currentZoom: currentZoom,
                      maxZoom: min(5.0, maxZoom),
                      lockedMainSubjectRect: lockedMainSubjectRect,
                      modelID: modelID,
                      elapsedMs: max(1.0, (Self.monotonicTime() - startTime) * 1000.0)
                  ) else {
                return nil
            }
            return parsed
        } catch {
            return nil
        }
    }

    // MARK: - Prompt Engineering (Unconstrained Photography Thinking Across All 31 Guidelines)

    private func buildPrompt(
        currentZoom: CGFloat,
        maxZoom: CGFloat,
        lockedMainSubjectRect: CGRect?,
        preferredGuideline: CompositionGuideline?
    ) -> String {
        let validIDs = CompositionGuideline.allVisibleCases.map(\.rawValue).joined(separator: ", ")
        var lockNote = ""
        if let rect = lockedMainSubjectRect {
            lockNote = String(
                format: "\nUSER LOCKED MAIN SUBJECT (MUST keep as primary subject): [x=%.3f, y=%.3f, w=%.3f, h=%.3f] in normalized top-left [0..1] coordinates.",
                Double(rect.minX), Double(rect.minY), Double(rect.width), Double(rect.height)
            )
        }
        var prefNote = ""
        if let pref = preferredGuideline, pref.isVisible {
            prefNote = "\nUser currently has guideline '\(pref.rawValue)' enabled; prefer it if visually strong, otherwise choose a better one."
        }
        return """
        You are an editorial master photographer guiding a live iPhone viewfinder shot.
        Analyze this photograph cleanly and choose the single strongest composition guideline from this exact list of 31 guidelines (DO NOT default lazily to rule_of_thirds unless it genuinely outperforms more specific geometric guides):
        [\(validIDs)]
        Current zoom: \(String(format: "%.2fx", Double(currentZoom))), allowed zoom range: 1.0x to \(String(format: "%.1fx", Double(maxZoom))).\(lockNote)\(prefNote)

        Coordinate convention: normalized [0.0..1.0], origin at TOP-LEFT (x=0 left, y=0 top).
        If the subject is clipped at any frame edge, DO NOT zoom in further; instead guide the photographer to pan toward the clipped edge to include the full subject cleanly.

        Return STRICT JSON ONLY (no markdown, no explanation outside JSON):
        {
          "guideline": "<one exact id from the 31 guidelines above>",
          "alternative_guideline": "<a distinct second-best id from the list>",
          "subject_label_vi": "<1-2 word Vietnamese noun, e.g. Túi, Người, Ly nước, Mèo, Hoa, Kiến trúc>",
          "subject_box": [x, y, width, height],
          "target_anchor": [tx, ty],
          "recommended_zoom": 1.0,
          "coaching_vi": "<1 concise natural Vietnamese sentence (<=18 words) telling the photographer exactly how to move the camera to align the subject onto the chosen guideline>"
        }
        """
    }

    // MARK: - Multi-Provider Request Builder

    private func buildURLRequest(
        provider: AICloudProvider,
        modelID: String,
        apiKey: String,
        customEndpoint: String,
        base64JPEG: String,
        prompt: String
    ) -> URLRequest? {
        switch provider {
        case .googleGemini:
            let cleanModel = modelID.isEmpty ? provider.defaultModelID : modelID.replacingOccurrences(of: "models/", with: "")
            guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(cleanModel):generateContent") else {
                return nil
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
            let body: [String: Any] = [
                "contents": [[
                    "parts": [
                        ["text": prompt],
                        ["inline_data": ["mime_type": "image/jpeg", "data": base64JPEG]]
                    ]
                ]],
                "generationConfig": [
                    "temperature": 0.2,
                    "maxOutputTokens": 260,
                    "responseMimeType": "application/json"
                ]
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            return req

        case .anthropic:
            guard let url = URL(string: provider.defaultChatCompletionsURL) else { return nil }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            let body: [String: Any] = [
                "model": modelID.isEmpty ? provider.defaultModelID : modelID,
                "max_tokens": 260,
                "temperature": 0.2,
                "messages": [[
                    "role": "user",
                    "content": [
                        ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": base64JPEG]],
                        ["type": "text", "text": prompt]
                    ]
                ]]
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            return req

        default:
            // OpenAI-compatible (Groq, OpenRouter, Pollinations, OpenAI, xAI, DeepSeek, Custom)
            let urlStr = (provider == .custom && !customEndpoint.isEmpty)
                ? customEndpoint
                : provider.defaultChatCompletionsURL
            guard let url = URL(string: urlStr) else { return nil }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            let body: [String: Any] = [
                "model": modelID.isEmpty ? provider.defaultModelID : modelID,
                "temperature": 0.2,
                "max_tokens": 260,
                "messages": [[
                    "role": "user",
                    "content": [
                        ["type": "text", "text": prompt],
                        ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(base64JPEG)"]]
                    ]
                ]]
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            return req
        }
    }

    // MARK: - Response Extraction & Strict Validation

    private func extractResponseText(from data: Data, provider: AICloudProvider) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        switch provider {
        case .googleGemini:
            if let candidates = root["candidates"] as? [[String: Any]],
               let content = candidates.first?["content"] as? [String: Any],
               let parts = content["parts"] as? [[String: Any]] {
                let joined = parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
                return joined.isEmpty ? nil : joined
            }
            return nil
        case .anthropic:
            if let content = root["content"] as? [[String: Any]] {
                let joined = content.compactMap { $0["text"] as? String }.joined(separator: "\n")
                return joined.isEmpty ? nil : joined
            }
            return nil
        default:
            if let choices = root["choices"] as? [[String: Any]],
               let message = choices.first?["message"] as? [String: Any],
               let text = message["content"] as? String {
                return text
            }
            return nil
        }
    }

    public func parseCloudJSON(
        rawText: String,
        currentZoom: CGFloat,
        maxZoom: CGFloat,
        lockedMainSubjectRect: CGRect?,
        modelID: String,
        elapsedMs: Double
    ) -> AIComposeV2Result? {
        guard let start = rawText.firstIndex(of: "{"),
              let end = rawText.lastIndex(of: "}"),
              start < end else {
            return nil
        }
        let jsonString = String(rawText[start...end])
        guard let jsonData = jsonString.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            return nil
        }

        let rawGuide = (obj["guideline"] as? String) ?? "rule_of_thirds"
        let guideline = CompositionGuideline.match(from: rawGuide)
        let labelVi = ((obj["subject_label_vi"] as? String) ?? "Chủ thể")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let safeLabel = labelVi.isEmpty ? "Chủ thể" : String(labelVi.prefix(18))

        let subjectRect: CGRect = {
            if let locked = lockedMainSubjectRect {
                return MainSubjectTrackerMath.clampNormalizedRect(locked)
            }
            if let box = obj["subject_box"] as? [Any], box.count >= 4 {
                let vals = box.compactMap { ($0 as? NSNumber)?.doubleValue }
                if vals.count >= 4 {
                    return MainSubjectTrackerMath.clampNormalizedRect(CGRect(
                        x: vals[0], y: vals[1], width: vals[2], height: vals[3]
                    ))
                }
            }
            return CGRect(x: 0.32, y: 0.30, width: 0.36, height: 0.40)
        }()

        let targetAnchor: CGPoint = {
            if let pt = obj["target_anchor"] as? [Any], pt.count >= 2 {
                let vals = pt.compactMap { ($0 as? NSNumber)?.doubleValue }
                if vals.count >= 2 {
                    let x = max(0.12, min(0.88, vals[0]))
                    let y = max(0.12, min(0.88, vals[1]))
                    return CGPoint(x: x, y: y)
                }
            }
            return CompositionGuidelineGeometry.nearestAnchor(
                to: CGPoint(x: subjectRect.midX, y: subjectRect.midY),
                guideline: guideline
            )
        }()

        let rawZoom = (obj["recommended_zoom"] as? NSNumber)?.doubleValue ?? Double(currentZoom)
        let clipped = AIComposeV2EdgeClip.detect(for: subjectRect)
        let safeZoom: CGFloat = clipped.isEmpty
            ? CGFloat(max(1.0, min(Double(maxZoom), rawZoom)))
            : max(1.0, currentZoom)

        let subject = AIComposeV2Subject(
            rect: subjectRect,
            rawLabel: "cloud_subject",
            displayNameVietnamese: safeLabel,
            confidence: 0.92,
            isUserLocked: lockedMainSubjectRect != nil,
            isPortrait: safeLabel.lowercased().contains("người") || safeLabel.lowercased().contains("chân dung"),
            clippedEdges: clipped
        )

        let rawCoach = ((obj["coaching_vi"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let coaching = rawCoach.isEmpty
            ? AIComposeV2Engine.composeCoachingSentence(
                subject: subject,
                guideline: guideline,
                targetAnchor: targetAnchor,
                currentZoom: currentZoom,
                recommendedZoom: safeZoom,
                rollDegrees: 0,
                isAligned: false
            )
            : rawCoach

        let relZ = max(1.0, safeZoom / max(1.0, currentZoom))
        let cropW = 1.0 / relZ
        let cropH = 1.0 / relZ
        let cropRect = CGRect(
            x: max(0, min(1 - cropW, subject.visualAnchor.x - targetAnchor.x * cropW)),
            y: max(0, min(1 - cropH, subject.visualAnchor.y - targetAnchor.y * cropH)),
            width: cropW,
            height: cropH
        )

        let primary = AIComposeV2Plan(
            guideline: guideline,
            orientation: .normal,
            subject: subject,
            targetAnchor: targetAnchor,
            idealCropRect: cropRect,
            recommendedZoom: safeZoom,
            initialCoachingText: coaching,
            gaicScore: 0.85,
            sampScore: 0.85,
            charmScore: 0.85,
            geometryScore: 0.88,
            compositeScore: 0.86,
            sourceTag: "cloud:\(modelID)"
        )

        var alternatives: [AIComposeV2Plan] = []
        if let altRaw = obj["alternative_guideline"] as? String {
            let altGuide = CompositionGuideline.match(from: altRaw)
            if altGuide != guideline && altGuide.isVisible {
                let altAnchor = CompositionGuidelineGeometry.nearestAnchor(
                    to: subject.visualAnchor,
                    guideline: altGuide
                )
                let altCoach = AIComposeV2Engine.composeCoachingSentence(
                    subject: subject,
                    guideline: altGuide,
                    targetAnchor: altAnchor,
                    currentZoom: currentZoom,
                    recommendedZoom: safeZoom,
                    rollDegrees: 0,
                    isAligned: false
                )
                alternatives.append(AIComposeV2Plan(
                    guideline: altGuide,
                    orientation: .normal,
                    subject: subject,
                    targetAnchor: altAnchor,
                    idealCropRect: cropRect,
                    recommendedZoom: safeZoom,
                    initialCoachingText: altCoach,
                    gaicScore: 0.78,
                    sampScore: 0.78,
                    charmScore: 0.78,
                    geometryScore: 0.80,
                    compositeScore: 0.79,
                    sourceTag: "cloud:\(modelID)"
                ))
            }
        }

        return AIComposeV2Result(
            primaryPlan: primary,
            alternativePlans: alternatives,
            sceneSignature: .neutral,
            analysisDurationMs: elapsedMs,
            usedModels: ["Cloud:\(modelID)"]
        )
    }

    private static func monotonicTime() -> CFTimeInterval {
        #if canImport(QuartzCore)
        return CACurrentMediaTime()
        #else
        return ProcessInfo.processInfo.systemUptime
        #endif
    }
}
