import Foundation
import ImageIO
import UIKit
import CoreGraphics
import QuartzCore
import Security
import Network

// MARK: - Real-time Network Connectivity Monitor (Wifi / 4G / Offline Auto-Routing)
public final class NetworkMonitor: @unchecked Sendable {
    public static let shared = NetworkMonitor()

    public private(set) var isConnected: Bool = true
    public private(set) var isCellular: Bool = false
    public private(set) var isWiFi: Bool = false

    private let monitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "com.alignai.networkMonitor", qos: .utility)
    private let lock = NSLock()

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self = self else { return }
            self.lock.lock()
            self.isConnected = (path.status == .satisfied)
            self.isCellular = path.isExpensive || path.usesInterfaceType(.cellular)
            self.isWiFi = path.usesInterfaceType(.wifi)
            self.lock.unlock()
        }
        monitor.start(queue: monitorQueue)
    }

    public func checkConnection() -> (isConnected: Bool, isCellular: Bool, isWiFi: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (isConnected, isCellular, isWiFi)
    }

    deinit {
        monitor.cancel()
    }
}

// MARK: - Keychain Security Helper
public struct KeychainHelper {
    public static let standard = KeychainHelper()
    private let service = "com.alignai.camera.keychain"

    public func save(_ string: String, forKey key: String) {
        guard let data = string.data(using: .utf8) else { return }
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: key
        ]
        SecItemDelete(query as CFDictionary)

        var newQuery = query
        newQuery[kSecValueData] = data
        SecItemAdd(newQuery as CFDictionary, nil)
    }

    public func read(forKey key: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: key,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]
        var dataTypeRef: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &dataTypeRef)
        if status == errSecSuccess, let data = dataTypeRef as? Data {
            return String(data: data, encoding: .utf8)
        }
        return nil
    }

    public func delete(forKey key: String) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: key
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - 2026 Multi-Provider AI Gateway Architecture
public enum AICloudProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case pollinations = "pollinations"
    case googleGemini = "google_gemini"
    case groq         = "groq"
    case openRouter   = "openrouter"
    case openAI       = "openai"
    case anthropic    = "anthropic"
    case deepSeek     = "deepseek"
    case xAI          = "xai"
    case custom       = "custom_openai"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .pollinations: return "Pollinations AI (enter.pollinations.ai)"
        case .googleGemini: return "Google AI Studio (Gemini 2026 • Miễn phí)"
        case .groq:         return "Groq Cloud (LPU Siêu tốc • Miễn phí)"
        case .openRouter:   return "OpenRouter (Đa Model 2026)"
        case .openAI:       return "OpenAI API (GPT-4o / GPT-4.1)"
        case .anthropic:    return "Anthropic API (Claude 3.7 / 3.5)"
        case .xAI:          return "xAI API (Grok 2 Vision)"
        case .deepSeek:     return "DeepSeek API (VL2 / V3)"
        case .custom:       return "Tùy chỉnh (OpenAI-Compatible)"
        }
    }

    public var shortBadge: String {
        switch self {
        case .pollinations: return "Pollinations"
        case .googleGemini: return "Google Gemini"
        case .groq:         return "Groq LPU"
        case .openRouter:   return "OpenRouter"
        case .openAI:       return "OpenAI"
        case .anthropic:    return "Anthropic"
        case .deepSeek:     return "DeepSeek"
        case .xAI:          return "xAI Grok"
        case .custom:       return "Custom API"
        }
    }

    public var summarySubtitle: String {
        switch self {
        case .googleGemini: return "Google AI Studio · Gemini 3.1 / 3.5 / 3.6 / 3.8 Miễn phí · Nhanh ~2s"
        case .groq:         return "Chip LPU chuyên dụng · Thị giác siêu tốc < 0.6s · Miễn phí"
        case .openRouter:   return "Cổng đa mô hình Vision · Tự xoay vòng dự phòng khi bận"
        case .pollinations: return "Cổng AI mở Pollinations · Tốc độ nhanh · Tiết kiệm"
        case .openAI:       return "OpenAI trực tiếp · GPT-4o / GPT-4.1 / GPT-5 Vision"
        case .anthropic:    return "Anthropic trực tiếp · Claude Sonnet Vision"
        case .deepSeek:     return "DeepSeek API · VL2 / V3"
        case .xAI:          return "xAI trực tiếp · Grok Vision"
        case .custom:       return "Máy chủ tương thích chuẩn OpenAI (/v1/chat/completions)"
        }
    }

    public static func detectProvider(fromKey rawKey: String) -> AICloudProvider? {
        let clean = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        if clean.hasPrefix("AIzaSy") || clean.hasPrefix("AQ.") { return .googleGemini }
        if clean.hasPrefix("gsk_") { return .groq }
        if clean.hasPrefix("sk-or-v1-") { return .openRouter }
        if clean.hasPrefix("sk-ant-") { return .anthropic }
        if clean.hasPrefix("xai-") { return .xAI }
        if clean.hasPrefix("sk-proj-") || clean.hasPrefix("sk-svcacct-") { return .openAI }
        return nil
    }

    public var defaultChatCompletionsURL: String {
        switch self {
        case .pollinations: return "https://gen.pollinations.ai/v1/chat/completions"
        case .googleGemini: return "https://generativelanguage.googleapis.com/v1beta/models"
        case .groq:         return "https://api.groq.com/openai/v1/chat/completions"
        case .openRouter:   return "https://openrouter.ai/api/v1/chat/completions"
        case .openAI:       return "https://api.openai.com/v1/chat/completions"
        case .anthropic:    return "https://api.anthropic.com/v1/messages"
        case .deepSeek:     return "https://api.deepseek.com/v1/chat/completions"
        case .xAI:          return "https://api.x.ai/v1/chat/completions"
        case .custom:       return "https://api.openai.com/v1/chat/completions"
        }
    }

    public var defaultModelsURL: String {
        switch self {
        case .pollinations: return "https://gen.pollinations.ai/v1/models"
        case .googleGemini: return "https://generativelanguage.googleapis.com/v1beta/models"
        case .groq:         return "https://api.groq.com/openai/v1/models"
        case .openRouter:   return "https://openrouter.ai/api/v1/models"
        case .openAI:       return "https://api.openai.com/v1/models"
        case .anthropic:    return "https://api.anthropic.com/v1/models"
        case .deepSeek:     return "https://api.deepseek.com/v1/models"
        case .xAI:          return "https://api.x.ai/v1/models"
        case .custom:       return ""
        }
    }

    public var keyPlaceholder: String {
        switch self {
        case .pollinations: return "Dán Pollinations Key (từ enter.pollinations.ai)..."
        case .googleGemini: return "Dán Google AI Studio Key (AIzaSy... / AQ....)"
        case .groq:         return "Dán Groq API Key (gsk_...)"
        case .openRouter:   return "Dán OpenRouter Key (sk-or-v1-...)"
        case .openAI:       return "Dán OpenAI API Key (sk-proj-...)"
        case .anthropic:    return "Dán Anthropic Key (sk-ant-...)"
        case .deepSeek:     return "Dán DeepSeek API Key (sk-...)"
        case .xAI:          return "Dán xAI API Key (xai-...)"
        case .custom:       return "Dán Bearer API Key..."
        }
    }

    public var defaultModelID: String {
        switch self {
        case .pollinations: return "openai/gpt-5.4-nano"
        case .googleGemini: return "gemini-3.5-flash-lite"
        case .groq:         return "qwen/qwen3.8-27b"
        case .openRouter:   return "google/gemini-2.0-flash-exp:free"
        case .openAI:       return "gpt-4o-mini"
        case .anthropic:    return "claude-3-5-sonnet-20241022"
        case .deepSeek:     return "deepseek-chat"
        case .xAI:          return "grok-2-vision-1212"
        case .custom:       return "gpt-4o-mini"
        }
    }
}

public struct AIConnectionProfile: Identifiable, Codable, Equatable {
    public var id: UUID
    public var label: String
    public var provider: AICloudProvider
    public var customEndpoint: String
    public var modelID: String
    public var apiKeyPreview: String

    public init(id: UUID = UUID(), label: String, provider: AICloudProvider, customEndpoint: String = "", modelID: String, apiKeyPreview: String) {
        self.id = id
        self.label = label
        self.provider = provider
        self.customEndpoint = customEndpoint
        self.modelID = modelID
        self.apiKeyPreview = apiKeyPreview
    }
}

// MARK: - Supported AI Vision Models (2026 Full Catalog)
public enum AIVisionModel: String, CaseIterable, Identifiable {
    case pollinationsGPT54Nano = "pollinations/gpt-5.4-nano"
    case pollinationsGPT54Mini = "pollinations/gpt-5.4-mini"
    case pollinationsOpenAI = "pollinations/gpt-4o-mini"
    // Official 2026 Google Gemini Models (Live-Verified Free GA & Evergreen on generateContent API)
    case gemini31FlashLiteDirect = "gemini-3.1-flash-lite"
    case gemini35FlashLiteDirect = "gemini-3.5-flash-lite"
    case geminiFlashLiteLatest = "gemini-flash-lite-latest"
    case gemini36FlashDirect = "gemini-3.6-flash"
    case gemini38FlashDirect = "gemini-3.8-flash"
    case gemini4HydrogenDirect = "gemini-4-hydrogen"
    case gemini20FlashFree = "google/gemini-2.0-flash-exp:free"
    case groqLlama4Scout = "meta-llama/llama-4-scout-17b-16e-instruct"
    case groqLlama4Maverick = "meta-llama/llama-4-maverick-17b-128e-instruct"
    case groqQwen38 = "qwen/qwen3.8-27b"
    case groqLlama32_11BDirect = "llama-3.2-11b-vision-preview"
    case groqLlama32_90BDirect = "llama-3.2-90b-vision-preview"
    case freeVision = "google/gemma-4-31b-it:free"
    case gemini25FlashFree = "google/gemini-2.5-flash-preview:free"
    case qwen25VL72BFree = "qwen/qwen2.5-vl-72b-instruct:free"
    case qwen25VL32BFree = "qwen/qwen2.5-vl-32b-instruct:free"
    case qwen3VLFree = "qwen/qwen3-vl-32b-instruct:free"
    case llama4MaverickFree = "meta-llama/llama-4-maverick:free"
    case llama4ScoutFree = "meta-llama/llama-4-scout:free"
    case pixtral12BFree = "mistralai/pixtral-12b:free"
    case kimiVLThinkingFree = "moonshotai/kimi-vl-a3b-thinking:free"
    case autoStrongest = "auto"
    case gemini31FlashLite = "google/gemini-3.1-flash-lite-preview"
    case gemini31Pro = "google/gemini-3.1-pro-preview"
    case gemini37Flash = "google/gemini-3.7-flash"
    case gemini36Flash = "google/gemini-3.6-flash"
    case gemini35Flash = "google/gemini-3.5-flash"
    case gemini25Flash = "google/gemini-2.5-flash"
    case gemini25Pro = "google/gemini-2.5-pro"
    case gemini20Flash = "google/gemini-2.0-flash-001"
    case geminiFlash15 = "google/gemini-flash-1.5"
    case geminiPro15 = "google/gemini-pro-1.5"
    case gpt5 = "openai/gpt-5-chat"
    case gpt5Mini = "openai/gpt-5-mini"
    case gpt41 = "openai/gpt-4.1"
    case gpt41Mini = "openai/gpt-4.1-mini"
    case o4MiniHigh = "openai/o4-mini-high"
    case gpt4oMini = "openai/gpt-4o-mini"
    case claude45Sonnet = "anthropic/claude-sonnet-4.5"
    case claude4Sonnet = "anthropic/claude-sonnet-4"
    case claude37Sonnet = "anthropic/claude-3.7-sonnet"
    case claude35Haiku = "anthropic/claude-3.5-haiku"
    case grok4Vision = "x-ai/grok-4"
    case qwen25VL72B = "qwen/qwen2.5-vl-72b-instruct"
    case llamaVision = "meta-llama/llama-3.2-11b-vision-instruct"
    // Bổ sung Model mới nhất 2026 (Giữ nguyên 100% model cũ)
    case gemini20ProExp = "google/gemini-2.0-pro-exp-02-05"
    case gemini15Flash8B = "google/gemini-1.5-flash-8b"
    case gpt45 = "openai/gpt-4.5-preview"
    case gpt4o = "openai/gpt-4o"
    case o1 = "openai/o1"
    case o3Mini = "openai/o3-mini"
    case claude35Sonnet = "anthropic/claude-3.5-sonnet"
    case groqLlama33 = "groq/llama-3.3-70b-versatile"
    case groqLlama32_90B = "groq/llama-3.2-90b-vision-preview"
    case deepseekChat = "deepseek/deepseek-chat"
    case deepseekReasoner = "deepseek/deepseek-reasoner"
    case deepseekVL2 = "deepseek/deepseek-vl2"
    case grok2Vision = "x-ai/grok-2-vision-1212"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .pollinationsGPT54Nano:  return "GPT-5.4 Nano (Pollinations • Miễn phí 100%)"
        case .pollinationsGPT54Mini:  return "GPT-5.4 Mini (Pollinations • Miễn phí 100%)"
        case .pollinationsOpenAI:     return "GPT-4o Mini (Pollinations AI • Cần Pollen)"
        case .gemini35FlashLiteDirect: return "Gemini 3.5 Flash-Lite (Ổn định & nhanh ~2.5–4s · Free GA · Khuyên dùng)"
        case .geminiFlashLiteLatest:   return "Gemini Flash-Lite Latest (Tự cập nhật lâu dài · Free)"
        case .gemini31FlashLiteDirect: return "Gemini 3.1 Flash-Lite (Nhẹ & nhanh · Free GA)"
        case .gemini36FlashDirect:     return "Gemini 3.6 Flash (Tọa độ chuẩn xác cao · Free GA)"
        case .gemini38FlashDirect:     return "Gemini 3.8 Flash (Thế hệ 3.8 mới · Tư duy bố cục sâu · Free)"
        case .gemini4HydrogenDirect:   return "Gemini 4 Hydrogen (Thử nghiệm · Tự dự phòng khi bận)"
        case .gemini20FlashFree:      return "Gemini 2.0 Flash (OpenRouter • Miễn phí)"
        case .groqLlama4Scout:        return "Llama 4 Scout 17B Vision (Groq LPU • Chuyên Ảnh • Free)"
        case .groqLlama4Maverick:     return "Llama 4 Maverick 17B Vision (Groq LPU • Siêu tốc • Free)"
        case .groqQwen38:             return "Qwen 3.8 27B Vision (Groq LPU Siêu tốc • Free)"
        case .groqLlama32_11BDirect:  return "Llama 3.2 11B Vision (Groq • Cũ/Ngừng hỗ trợ)"
        case .groqLlama32_90BDirect:  return "Llama 3.2 90B Vision (Groq • Cũ/Ngừng hỗ trợ)"
        case .freeVision:         return "Gemma 4 31B Vision (Miễn phí)"
        case .gemini25FlashFree:  return "Gemini 2.5 Flash (OpenRouter • Miễn phí)"
        case .qwen25VL72BFree:    return "Qwen 2.5 VL 72B (Bậc thầy Bố cục & Màu • Miễn phí)"
        case .qwen25VL32BFree:    return "Qwen 2.5 VL 32B (Chuyên gia Nhiếp ảnh • Miễn phí)"
        case .qwen3VLFree:        return "Qwen 3 VL 32B (Miễn phí)"
        case .llama4MaverickFree: return "Llama 4 Maverick 17B (Miễn phí)"
        case .llama4ScoutFree:    return "Llama 4 Scout 17B (OpenRouter • Miễn phí)"
        case .pixtral12BFree:     return "Mistral Pixtral 12B Vision (Nhiếp ảnh • Miễn phí)"
        case .kimiVLThinkingFree: return "Kimi VL Thinking (Suy luận Bố cục 3D • Miễn phí)"
        case .autoStrongest:      return "Tự động chọn Model 2026 mạnh nhất"
        case .gemini31FlashLite:  return "Gemini 3.1 Flash Lite (2026 Siêu tốc)"
        case .gemini31Pro:        return "Gemini 3.1 Pro (2026 Cao cấp)"
        case .gemini37Flash:      return "Gemini 3.7 Flash"
        case .gemini36Flash:      return "Gemini 3.6 Flash"
        case .gemini35Flash:      return "Gemini 3.5 Flash"
        case .gemini25Flash:      return "Gemini 2.5 Flash Vision"
        case .gemini25Pro:        return "Gemini 2.5 Pro Vision"
        case .gemini20Flash:      return "Gemini 2.0 Flash"
        case .gemini20ProExp:     return "Gemini 2.0 Pro Exp (Google)"
        case .geminiFlash15:      return "Gemini 1.5 Flash"
        case .geminiPro15:        return "Gemini 1.5 Pro"
        case .gemini15Flash8B:    return "Gemini 1.5 Flash 8B (Google)"
        case .gpt5:               return "OpenAI GPT-5 Vision (2026 Flagship)"
        case .gpt5Mini:           return "OpenAI GPT-5 Mini Vision (Nhanh)"
        case .gpt45:              return "OpenAI GPT-4.5 Preview (2026)"
        case .gpt4o:              return "OpenAI GPT-4o Omni Vision"
        case .gpt41:              return "OpenAI GPT-4.1 Vision"
        case .gpt41Mini:          return "OpenAI GPT-4.1 Mini (Tiết kiệm)"
        case .o1:                 return "OpenAI o1 Reasoning Vision"
        case .o3Mini:             return "OpenAI o3-mini Vision (2026)"
        case .o4MiniHigh:         return "OpenAI o4-mini High (Suy luận ảnh)"
        case .gpt4oMini:          return "OpenAI GPT-4o Mini"
        case .claude45Sonnet:     return "Claude 4.5 Sonnet Vision (2026)"
        case .claude4Sonnet:      return "Claude 4 Sonnet Vision"
        case .claude37Sonnet:     return "Claude 3.7 Sonnet Vision"
        case .claude35Sonnet:     return "Claude 3.5 Sonnet Vision"
        case .claude35Haiku:      return "Claude 3.5 Haiku"
        case .groqLlama33:        return "Groq Llama 3.3 70B Versatile"
        case .groqLlama32_90B:    return "Groq Llama 3.2 90B Vision"
        case .deepseekChat:       return "DeepSeek V3 Chat (DeepSeek)"
        case .deepseekReasoner:   return "DeepSeek R1 Reasoner (DeepSeek)"
        case .deepseekVL2:        return "DeepSeek VL2 Vision (DeepSeek)"
        case .grok2Vision:        return "xAI Grok 2 Vision"
        case .grok4Vision:        return "xAI Grok 4 Vision (2026)"
        case .qwen25VL72B:        return "Qwen 2.5 VL 72B Instruct"
        case .llamaVision:        return "Llama 3.2 11B Vision"
        }
    }

    public var shortName: String {
        switch self {
        case .pollinationsGPT54Nano:  return "GPT-5.4 Nano"
        case .pollinationsGPT54Mini:  return "GPT-5.4 Mini"
        case .pollinationsOpenAI:     return "GPT-4o Mini"
        case .gemini31FlashLiteDirect: return "Gemini 3.1 Lite"
        case .gemini35FlashLiteDirect: return "Gemini 3.5 Lite"
        case .geminiFlashLiteLatest:   return "Gemini Lite Latest"
        case .gemini36FlashDirect:     return "Gemini 3.6 Flash"
        case .gemini38FlashDirect:     return "Gemini 3.8 Flash"
        case .gemini4HydrogenDirect:   return "Gemini 4 Hydrogen"
        case .gemini20FlashFree:      return "Gemini 2.0 Free"
        case .groqLlama4Scout:        return "Llama 4 Scout"
        case .groqLlama4Maverick:     return "Llama 4 Maverick"
        case .groqQwen38:             return "Qwen 3.8 27B"
        case .groqLlama32_11BDirect:  return "Llama 3.2 11B (Groq)"
        case .groqLlama32_90BDirect:  return "Llama 3.2 90B (Groq)"
        case .freeVision:             return "Gemma 4 31B"
        case .gemini25FlashFree:      return "Gemini 2.5 Free"
        case .qwen25VL72BFree:        return "Qwen 2.5 VL 72B"
        case .qwen25VL32BFree:        return "Qwen 2.5 VL 32B"
        case .qwen3VLFree:            return "Qwen 3 VL"
        case .llama4MaverickFree:     return "Llama 4 Maverick"
        case .llama4ScoutFree:        return "Llama 4 Scout"
        case .pixtral12BFree:         return "Pixtral 12B"
        case .kimiVLThinkingFree:     return "Kimi VL 3D"
        case .autoStrongest:          return "Auto Mạnh Nhất"
        case .gemini31FlashLite:      return "Gemini 3.1 Lite"
        case .gemini31Pro:            return "Gemini 3.1 Pro"
        case .gemini37Flash:          return "Gemini 3.7 Flash"
        case .gemini36Flash:          return "Gemini 3.6 Flash"
        case .gemini35Flash:          return "Gemini 3.5 Flash"
        case .gemini25Flash:          return "Gemini 2.5 Flash"
        case .gemini25Pro:            return "Gemini 2.5 Pro"
        case .gemini20Flash:          return "Gemini 2.0 Flash"
        case .gemini20ProExp:         return "Gemini 2.0 Pro"
        case .geminiFlash15:          return "Gemini 1.5 Flash"
        case .geminiPro15:            return "Gemini 1.5 Pro"
        case .gemini15Flash8B:        return "Gemini 1.5 8B"
        case .gpt5:                   return "GPT-5 Vision"
        case .gpt5Mini:               return "GPT-5 Mini"
        case .gpt45:                  return "GPT-4.5 Preview"
        case .gpt4o:                  return "GPT-4o"
        case .gpt41:                  return "GPT-4.1"
        case .gpt41Mini:              return "GPT-4.1 Mini"
        case .o1:                     return "o1 Vision"
        case .o3Mini:                 return "o3-mini"
        case .o4MiniHigh:             return "o4-mini High"
        case .gpt4oMini:              return "GPT-4o Mini"
        case .claude45Sonnet:         return "Claude 4.5 Sonnet"
        case .claude4Sonnet:          return "Claude 4 Sonnet"
        case .claude37Sonnet:         return "Claude 3.7 Sonnet"
        case .claude35Sonnet:         return "Claude 3.5 Sonnet"
        case .claude35Haiku:          return "Claude 3.5 Haiku"
        case .groqLlama33:            return "Llama 3.3 70B"
        case .groqLlama32_90B:        return "Llama 3.2 90B"
        case .deepseekChat:           return "DeepSeek V3"
        case .deepseekReasoner:       return "DeepSeek R1"
        case .deepseekVL2:            return "DeepSeek VL2"
        case .grok2Vision:            return "Grok 2 Vision"
        case .grok4Vision:            return "Grok 4 Vision"
        case .qwen25VL72B:            return "Qwen 2.5 VL"
        case .llamaVision:            return "Llama 3.2 11B"
        }
    }

    public var subtitle: String {
        switch self {
        case .pollinationsGPT54Nano, .pollinationsGPT54Mini:
            return "Phân tích ảnh trực tiếp từ Pollinations AI — Miễn phí 100%, không tốn Pollen"
        case .pollinationsOpenAI:
            return "Phân tích ảnh qua GPT-4o Mini trên Pollinations AI (yêu cầu tài khoản có Pollen)"
        case .gemini31FlashLiteDirect, .gemini35FlashLiteDirect, .geminiFlashLiteLatest, .gemini36FlashDirect, .gemini38FlashDirect, .gemini4HydrogenDirect:
            return "Trực tiếp Google AI Studio 2026 — Thị giác miễn phí & ổn định lâu dài"
        case .groqLlama4Scout, .groqLlama4Maverick, .groqQwen38:
            return "Groq LPU chip chuyên dụng — Nhận diện thị giác siêu tốc < 0.6 giây hoàn toàn miễn phí"
        case .groqLlama32_11BDirect, .groqLlama32_90BDirect:
            return "Groq LPU chip chuyên dụng — Model cũ (khuyến nghị dùng Llama 4 Scout / Qwen)"
        case .gemini20FlashFree, .freeVision, .gemini25FlashFree, .qwen25VL72BFree, .qwen25VL32BFree, .qwen3VLFree, .llama4MaverickFree, .llama4ScoutFree, .pixtral12BFree, .kimiVLThinkingFree:
            return "Model chuyên Nhiếp ảnh & Thị giác miễn phí qua OpenRouter — tự động xoay vòng dự phòng"
        case .gemini31FlashLite, .gemini25Flash, .gemini20Flash, .gemini15Flash8B, .gpt5Mini, .gpt41Mini, .gpt4oMini, .o3Mini:
            return "Tốc độ phản hồi cực nhanh (<1.2s), tối ưu tiết kiệm token"
        case .gemini31Pro, .gemini25Pro, .gemini20ProExp, .gpt5, .gpt45, .gpt4o, .claude45Sonnet, .claude4Sonnet, .claude37Sonnet, .o1, .o4MiniHigh:
            return "Độ chính xác bố cục & thẩm mỹ nhiếp ảnh đỉnh cao 2026"
        default:
            return "Mô hình thị giác đa phương thức thế hệ mới 2026"
        }
    }

    public var technicalModelID: String {
        switch self {
        case .autoStrongest:
            return "google/gemini-3.7-flash"
        case .qwen25VL72BFree:
            return "qwen/qwen2.5-vl-72b-instruct"
        case .qwen25VL32BFree:
            return "qwen/qwen2.5-vl-72b-instruct"
        case .qwen3VLFree:
            return "qwen/qwen3-vl-30b-a3b-instruct"
        case .pollinationsGPT54Nano:
            return "openai/gpt-4o-mini"
        case .pollinationsGPT54Mini:
            return "gemini"
        case .pollinationsOpenAI:
            return "openai/gpt-4o-mini"
        default:
            return rawValue
        }
    }

    /// Lọc danh sách Model phù hợp theo đúng Hãng API được chọn
    public static func models(for provider: AICloudProvider) -> [AIVisionModel] {
        switch provider {
        case .pollinations:
            return [
                .autoStrongest,
                .pollinationsGPT54Nano,
                .pollinationsGPT54Mini,
                .pollinationsOpenAI,
                .freeVision
            ]
        case .googleGemini:
            return [
                .autoStrongest,
                .gemini35FlashLiteDirect,
                .geminiFlashLiteLatest,
                .gemini31FlashLiteDirect,
                .gemini36FlashDirect,
                .gemini38FlashDirect,
                .gemini4HydrogenDirect
            ]
        case .groq:
            return [
                .autoStrongest,
                .groqLlama4Scout,
                .groqLlama4Maverick,
                .groqQwen38,
                .groqLlama33,
                .groqLlama32_11BDirect,
                .groqLlama32_90BDirect
            ]
        case .openAI:
            return [
                .autoStrongest,
                .gpt4oMini,
                .gpt4o,
                .gpt45,
                .gpt5,
                .gpt5Mini,
                .gpt41,
                .gpt41Mini,
                .o1,
                .o3Mini,
                .o4MiniHigh
            ]
        case .anthropic:
            return [
                .autoStrongest,
                .claude37Sonnet,
                .claude35Sonnet,
                .claude35Haiku,
                .claude4Sonnet,
                .claude45Sonnet
            ]
        case .deepSeek:
            return [
                .autoStrongest,
                .deepseekChat,
                .deepseekReasoner,
                .deepseekVL2
            ]
        case .xAI:
            return [
                .autoStrongest,
                .grok2Vision,
                .grok4Vision
            ]
        case .openRouter, .custom:
            return allCases
        }
    }

    /// Model mặc định tối ưu theo từng Hãng
    public static func defaultModel(for provider: AICloudProvider) -> AIVisionModel {
        switch provider {
        case .pollinations: return .pollinationsGPT54Nano
        case .googleGemini: return .gemini35FlashLiteDirect
        case .groq: return .groqQwen38
        case .openAI: return .gpt4oMini
        case .anthropic: return .claude37Sonnet
        case .deepSeek: return .deepseekChat
        case .xAI: return .grok2Vision
        case .openRouter: return .gemini20FlashFree
        case .custom: return .autoStrongest
        }
    }

    public static var autoFallbackChain: [String] {
        [
            "gemini-3.5-flash-lite",
            "gemini-flash-lite-latest",
            "gemini-3.1-flash-lite",
            "gemini-3.6-flash",
            "gemini-3.8-flash"
        ]
    }

    public static var freeFallbackChain: [String] {
        [
            "google/gemma-4-31b-it:free",
            "google/gemma-4-26b-a4b-it:free",
            "nvidia/nemotron-3.5-super-vl:free",
            "openrouter/free"
        ]
    }

    public static func normalizeModelID(_ raw: String, provider: AICloudProvider) -> String {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard provider == .openRouter else { return clean }
        let lower = clean.lowercased()

        if lower.contains("qwen") && (lower.contains("72b") || lower.contains("73b") || lower.contains("2.5") || lower.contains("vl")) {
            return "qwen/qwen2.5-vl-72b-instruct"
        }
        if lower == "qwen" || lower == "qwen2.5" || lower == "qwen-vl" {
            return "qwen/qwen2.5-vl-72b-instruct"
        }
        if lower.contains("qwen3") || lower.contains("qwen-3") {
            return "qwen/qwen3-vl-30b-a3b-instruct"
        }
        return clean
    }

    public static func fallbackChain(selected: AIVisionModel, customModelName: String, provider: AICloudProvider = .openRouter) -> [String] {
        let custom = customModelName.trimmingCharacters(in: .whitespacesAndNewlines)
        var preferred = custom.isEmpty ? selected.technicalModelID : custom

        if provider == .pollinations {
            var cleanModel = preferred.replacingOccurrences(of: ":free", with: "")
            if cleanModel == "auto" || cleanModel.isEmpty || cleanModel.contains("5.4") {
                cleanModel = "openai/gpt-4o-mini"
            } else if cleanModel == "openai/4omini" || cleanModel == "4omini" {
                cleanModel = "openai/gpt-4o-mini"
            } else if cleanModel == "pollinations/gpt-4o-mini" {
                cleanModel = "openai/gpt-4o-mini"
            } else if cleanModel == "pollinations/gpt-5.4-nano" {
                cleanModel = "openai/gpt-4o-mini"
            } else if cleanModel == "pollinations/gpt-5.4-mini" {
                cleanModel = "gemini"
            } else if cleanModel.contains("gemma-4") {
                cleanModel = "google/gemma-4-31b-it"
            }

            var chain = [cleanModel]
            let candidates = ["openai/gpt-4o-mini", "openai", "gemini", "google/gemma-4-31b-it"]
            for cand in candidates {
                if !chain.contains(cand) {
                    chain.append(cand)
                }
            }
            return chain
        }

        if provider == .googleGemini {
            var cleanModel = preferred
            if cleanModel.hasPrefix("models/") {
                cleanModel = String(cleanModel.dropFirst("models/".count))
            }
            if cleanModel.hasPrefix("google/") {
                cleanModel = String(cleanModel.dropFirst("google/".count))
            }
            cleanModel = cleanModel.replacingOccurrences(of: ":free", with: "")
            let lower = cleanModel.lowercased()
            // Tự động chuyển các model đã khai tử / trả phí / lỗi 404 / preview cũ / "auto" sang Gemini 3.5 Flash-Lite (GA ổn định & nhanh)
            if lower.contains("1.5") || lower.contains("2.0") || lower.contains("2.5") ||
               lower.contains("argon") || lower.contains("neon") || lower.contains("carbon") ||
               lower.contains("preview") || lower.contains("pro") || lower == "gemini-flash-latest" ||
               lower == "gemini-3.5-flash" || lower == "gemini-3.7-flash" || lower.contains("gemma") ||
               lower == "auto" || lower.isEmpty {
                cleanModel = "gemini-3.5-flash-lite"
            }

            // Chuỗi dự phòng 100% model Google AI Studio 2026 GA/Evergreen đã kiểm chứng HTTP 200 thực tế
            var chain = [cleanModel]
            let fallbacks = [
                "gemini-3.5-flash-lite",
                "gemini-flash-lite-latest",
                "gemini-3.1-flash-lite",
                "gemini-3.6-flash",
                "gemini-3.8-flash"
            ]
            for fb in fallbacks {
                if !chain.contains(fb) {
                    chain.append(fb)
                }
            }
            return chain
        } else if provider == .groq {
            var cleanModel = preferred
            if cleanModel.hasPrefix("groq/") {
                cleanModel = String(cleanModel.dropFirst("groq/".count))
            }
            cleanModel = cleanModel.replacingOccurrences(of: ":free", with: "")
            if cleanModel == "auto" || cleanModel == "llama-3.2-11b-vision-preview" || cleanModel == "llama-3.2-90b-vision-preview" || cleanModel.isEmpty {
                cleanModel = "qwen/qwen3.8-27b"
            }
            if selected != .autoStrongest && cleanModel != "llama-3.2-11b-vision-preview" && cleanModel != "llama-3.2-90b-vision-preview" {
                return [cleanModel]
            }
            return [cleanModel, "qwen/qwen3.8-27b"]
        } else if provider == .openAI {
            var cleanModel = preferred
            if cleanModel.hasPrefix("openai/") {
                cleanModel = String(cleanModel.dropFirst("openai/".count))
            }
            cleanModel = cleanModel.replacingOccurrences(of: ":free", with: "")
            if cleanModel == "auto" { cleanModel = "gpt-4o-mini" }
            if selected != .autoStrongest {
                return [cleanModel]
            }
            return [cleanModel, "gpt-4o-mini"]
        } else if provider == .anthropic {
            var cleanModel = preferred
            if cleanModel.hasPrefix("anthropic/") {
                cleanModel = String(cleanModel.dropFirst("anthropic/".count))
            }
            cleanModel = cleanModel.replacingOccurrences(of: ":free", with: "")
            if cleanModel == "auto" { cleanModel = "claude-3-7-sonnet-20250219" }
            if selected != .autoStrongest {
                return [cleanModel]
            }
            return [cleanModel, "claude-3-5-haiku-20241022"]
        } else if provider != .openRouter && preferred.contains("/") {
            let parts = preferred.split(separator: "/")
            if parts.count == 2 {
                preferred = String(parts[1]).replacingOccurrences(of: ":free", with: "")
            }
            return [preferred]
        }
        guard provider == .openRouter else {
            return [preferred]
        }

        if selected == .autoStrongest && custom.isEmpty {
            return autoFallbackChain
        }

        preferred = normalizeModelID(preferred, provider: .openRouter)

        if selected != .autoStrongest && !custom.isEmpty {
            if preferred.contains("qwen") {
                let candidates = [preferred, "google/gemma-4-31b-it:free", "google/gemini-2.5-flash", "openai/gpt-4o-mini"]
                var chain: [String] = []
                for cand in candidates {
                    if !chain.contains(cand) { chain.append(cand) }
                }
                return chain
            }
            return [preferred]
        }

        let freeOnly = (selected == .freeVision) || (preferred.hasSuffix(":free") || preferred == "openrouter/free")
        if freeOnly {
            var chain = [preferred]
            for cand in freeFallbackChain {
                if !chain.contains(cand) {
                    chain.append(cand)
                }
            }
            return chain
        }

        if preferred.contains("qwen") {
            let candidates = [preferred, "google/gemma-4-31b-it:free", "google/gemini-2.5-flash", "openai/gpt-4o-mini"]
            var chain: [String] = []
            for cand in candidates {
                if !chain.contains(cand) {
                    chain.append(cand)
                }
            }
            return chain
        }

        var chain = [preferred]
        for cand in autoFallbackChain {
            if !chain.contains(cand) {
                chain.append(cand)
            }
        }
        return chain
    }
}

// MARK: - Gemini Response Models

public struct ImageColorMetrics {
    public let averageLuma: Float
    public let avgRed: Float
    public let avgGreen: Float
    public let avgBlue: Float
    public let warmthCast: Float
    public let tintCast: Float
    public let contrastScore: Float
    public let lightingSummary: String
}

public struct GeminiColorRecipe {
    public let temperatureK: Float     // 3500 - 8500
    public let saturation: Float       // 0.70 - 1.40
    public let contrast: Float         // 0.85 - 1.30
    public let shadowLift: Float       // 0.00 - 0.25
    public let highlightRoll: Float    // 0.70 - 1.00
    public let grain: Float            // 0.00 - 0.05
    public let vignette: Float         // 0.00 - 0.35
    public let warmthShift: Float      // -0.40 đến +0.40
    public let tintShift: Float        // -0.30 đến +0.30
    public let exposureBias: Float     // -1.2 đến +1.2 EV
    public let colorGrade: AIColorGrade
    public let diagnosis: String       // Lời giải thích và chẩn đoán bối cảnh màu

    public var asAIColorParameters: AIColorParameters {
        return AIColorParameters(
            warmthShift: CGFloat(warmthShift),
            saturationBoost: CGFloat(saturation),
            contrastCurve: CGFloat(contrast),
            shadowLift: CGFloat(shadowLift),
            highlightRoll: CGFloat(highlightRoll),
            filmGrain: CGFloat(grain),
            vignetteAmount: CGFloat(vignette),
            colorGrade: colorGrade,
            exposureBias: CGFloat(exposureBias),
            tintShift: CGFloat(tintShift)
        )
    }

    public static let defaultRecipe = GeminiColorRecipe(
        temperatureK: 5500,
        saturation: 1.02,
        contrast: 1.02,
        shadowLift: 0.01,
        highlightRoll: 0.98,
        grain: 0.00,
        vignette: 0.00,
        warmthShift: 0.0,
        tintShift: 0.0,
        exposureBias: 0.0,
        colorGrade: .softwarm,
        diagnosis: "Màu sắc tự nhiên cân bằng"
    )
}

// MARK: - Gemini Structured Output Models (Codable — Supports Both Lean 2026 0..1000 Schema & Legacy Fields)
public struct GeminiStructuredFramingOutput: Codable {
    public let hero_box_2d: [Double]?
    public let focal_point: [Double]?
    public let frame_anchor: [Double]?
    public let target_x: Double?
    public let target_y: Double?
    public let suggested_zoom: Double?
    public let composition_rule: String?
    public let scene_type: String?
    public let explanation: String?
    public let recommended_preset: String?
    public let preset_explanation: String?
    public let recommended_ev_bias: Double?
    public let lighting_scene: String?
    public let subject_x: Double?
    public let subject_y: Double?
    public let subject_w: Double?
    public let subject_h: Double?
    public let subject_box_2d: [Double]?
    public let composition_anchor_x: Double?
    public let composition_anchor_y: Double?
    public let composition_x: Double?
    public let composition_y: Double?
    public let shot_scale: String?
    public let color_recipe: GeminiStructuredColorRecipe?

    public func toDictionary() -> [String: Any] {
        var dict: [String: Any] = [
            "suggested_zoom": suggested_zoom ?? 1.0,
            "composition_rule": composition_rule ?? "golden_ratio",
            "scene_type": scene_type ?? "general",
            "explanation": explanation ?? "AI phân tích bố cục hoàn tất",
            "recommended_preset": recommended_preset ?? ""
        ]
        if let tx = target_x { dict["target_x"] = tx }
        if let ty = target_y { dict["target_y"] = ty }
        if let pExp = preset_explanation { dict["preset_explanation"] = pExp }
        if let ev = recommended_ev_bias { dict["exposure_bias"] = ev }
        if let light = lighting_scene { dict["lighting_scene"] = light }
        if let box = hero_box_2d ?? subject_box_2d, box.count == 4 {
            dict["hero_box_2d"] = box
            dict["subject_box_2d"] = box
            let scale: Double = (box.max() ?? 0) > 1.5 ? 1000.0 : 1.0
            let ymin = max(0.0, min(1.0, box[0] / scale))
            let xmin = max(0.0, min(1.0, box[1] / scale))
            let ymax = max(ymin, min(1.0, box[2] / scale))
            let xmax = max(xmin, min(1.0, box[3] / scale))
            let bw = max(0.04, xmax - xmin)
            let bh = max(0.04, ymax - ymin)
            dict["subject_w"] = bw
            dict["subject_h"] = bh
            dict["subject_x"] = xmin + bw * 0.5
            dict["subject_y"] = ymin + bh * 0.38
        }
        if let fp = focal_point, fp.count >= 2 {
            dict["focal_point"] = fp
            let scale: Double = (fp.max() ?? 0) > 1.5 ? 1000.0 : 1.0
            dict["subject_y"] = max(0.0, min(1.0, fp[0] / scale))
            dict["subject_x"] = max(0.0, min(1.0, fp[1] / scale))
        }
        if let fa = frame_anchor, fa.count >= 2 {
            dict["frame_anchor"] = fa
            let scale: Double = (fa.max() ?? 0) > 1.5 ? 1000.0 : 1.0
            dict["composition_y"] = max(0.05, min(0.95, fa[0] / scale))
            dict["composition_x"] = max(0.05, min(0.95, fa[1] / scale))
        }
        if let sx = subject_x { dict["subject_x"] = sx }
        if let sy = subject_y { dict["subject_y"] = sy }
        if let sw = subject_w { dict["subject_w"] = sw }
        if let sh = subject_h { dict["subject_h"] = sh }
        if let cax = composition_x ?? composition_anchor_x { dict["composition_x"] = cax }
        if let cay = composition_y ?? composition_anchor_y { dict["composition_y"] = cay }
        if let scale = shot_scale { dict["shot_scale"] = scale }
        if let cr = color_recipe {
            dict["color_recipe"] = cr.toDictionary()
        }
        return dict
    }

    public func toFramingResponse(modelUsed: String, latencyMs: Int) -> GeminiFramingResponse {
        return GeminiService.parseGeminiResponse(toDictionary(), modelUsed: modelUsed, latencyMs: latencyMs)
    }
}

public struct GeminiStructuredColorRecipe: Codable {
    public let exposure_ev: Double?
    public let contrast: Double?
    public let highlights: Double?
    public let shadows: Double?
    public let warmth: Double?
    public let tint: Double?
    public let saturation: Double?
    public let vibrance: Double?
    public let sharpness: Double?
    public let vignette: Double?

    public func toDictionary() -> [String: Any] {
        var dict: [String: Any] = [:]
        if let v = exposure_ev { dict["exposure_bias"] = v }
        if let v = contrast { dict["contrast"] = v }
        if let v = highlights { dict["highlight_roll"] = v }
        if let v = shadows { dict["shadow_lift"] = v }
        if let v = warmth { dict["temperature_k"] = v }
        if let v = tint { dict["tint_shift"] = v }
        if let v = saturation { dict["saturation"] = v }
        if let v = vignette { dict["vignette"] = v }
        return dict
    }
}

public struct GeminiFramingResponse {
    public let targetX: CGFloat
    public let targetY: CGFloat
    public let suggestedZoom: CGFloat
    public let sceneType: DetectedSceneType
    public let colorRecipe: GeminiColorRecipe
    public let compositionRule: CompositionRule
    public let explanation: String
    public let modelUsed: String
    public let latencyMs: Int
    public let recommendedPreset: FilmPreset
    public let presetExplanation: String
    public let recommendedEVBias: Float?
    public let lightingScene: String?
    public let subjectX: CGFloat
    public let subjectY: CGFloat
    public let compositionAnchorX: CGFloat
    public let compositionAnchorY: CGFloat
    public let estimatedSubjectSize: CGSize?
    public let subjectBox: CGRect?
    public let shotScale: String

    public init(
        targetX: CGFloat,
        targetY: CGFloat,
        suggestedZoom: CGFloat,
        sceneType: DetectedSceneType,
        colorRecipe: GeminiColorRecipe,
        compositionRule: CompositionRule,
        explanation: String,
        modelUsed: String,
        latencyMs: Int,
        recommendedPreset: FilmPreset,
        presetExplanation: String,
        recommendedEVBias: Float? = nil,
        lightingScene: String? = nil,
        subjectX: CGFloat? = nil,
        subjectY: CGFloat? = nil,
        compositionAnchorX: CGFloat = 0.5,
        compositionAnchorY: CGFloat = 0.5,
        estimatedSubjectSize: CGSize? = nil,
        subjectBox: CGRect? = nil,
        shotScale: String = "medium_portrait"
    ) {
        self.targetX = targetX
        self.targetY = targetY
        self.suggestedZoom = suggestedZoom
        self.sceneType = sceneType
        self.colorRecipe = colorRecipe
        self.compositionRule = compositionRule
        self.explanation = explanation
        self.modelUsed = modelUsed
        self.latencyMs = latencyMs
        self.recommendedPreset = recommendedPreset
        self.presetExplanation = presetExplanation
        self.recommendedEVBias = recommendedEVBias
        self.lightingScene = lightingScene
        self.subjectX = subjectX ?? targetX
        self.subjectY = subjectY ?? targetY
        self.compositionAnchorX = compositionAnchorX
        self.compositionAnchorY = compositionAnchorY
        self.estimatedSubjectSize = estimatedSubjectSize
        self.subjectBox = subjectBox
        self.shotScale = shotScale
    }

    public func toScanResp(isPlan2: Bool = false) -> ScanResp {
        let focalLengthStr: String
        if suggestedZoom <= 1.15 {
            focalLengthStr = "26mm"
        } else if suggestedZoom <= 1.65 {
            focalLengthStr = "35mm"
        } else if suggestedZoom <= 2.2 {
            focalLengthStr = "50mm"
        } else {
            focalLengthStr = "70mm"
        }
        let width = estimatedSubjectSize?.width ?? 0.28
        let height = estimatedSubjectSize?.height ?? 0.38
        let normX = max(0.0, min(1.0 - width, targetX - width / 2.0))
        let normY = max(0.0, min(1.0 - height, targetY - height / 2.0))
        let subArea = SubAreaRectNormModel(x: normX, y: normY, w: width, h: height)
        let filter = AiCameraFilterModel(
            filterName: recommendedPreset.displayName,
            reason: presetExplanation
        )
        let data = ScanRespData(
            subAreaRectNorm: subArea,
            exifFocalLength: focalLengthStr,
            recommendedZoom: suggestedZoom,
            bodyRange: shotScale,
            composeReason: compositionRule.displayName,
            aiCameraFilter: filter,
            recommendedEVBias: recommendedEVBias ?? colorRecipe.exposureBias,
            isTargetMatch: true,
            isPlan2Telephoto: isPlan2
        )
        return ScanResp(code: 200, msg: "success", data: data)
    }
}

// MARK: - Errors

public enum GeminiError: LocalizedError {
    case noAPIKey
    case invalidAPIKey(String)
    case insufficientCredits
    case freeQuotaReached
    case rateLimited(String)
    case imageConversionFailed
    case invalidURL
    case networkError(Error)
    case invalidResponse
    case parseError(String)
    case allModelsFailed(String)

    public var errorDescription: String? {
        let providerName = GeminiService.shared.selectedProvider.displayName
        switch self {
        case .noAPIKey:
            return "Chưa cài đặt API Key. Mở Cài đặt để nhập key cho \(providerName)."
        case .invalidAPIKey(let msg):
            return "API Key không hợp lệ (\(providerName)): \(msg)."
        case .insufficientCredits:
            return "Tài khoản \(providerName) không đủ số dư/credits. Đã chuyển sang AI Neural Engine cục bộ."
        case .freeQuotaReached:
            return "\(providerName) đang giới hạn lượt yêu cầu. Đang dùng AI Neural Engine cục bộ."
        case .rateLimited(let msg):
            return "Model \(providerName) tạm thời bận hoặc hết hạn mức/quota: \(msg)."
        case .imageConversionFailed:
            return "Không thể chuyển đổi ảnh gửi AI."
        case .invalidURL:
            return "URL API không hợp lệ."
        case .networkError(let e):
            return "Lỗi mạng: \(e.localizedDescription)"
        case .invalidResponse:
            return "Dữ liệu \(providerName) trả về không đúng định dạng."
        case .parseError(let msg):
            return "Lỗi AI (\(msg))"
        case .allModelsFailed(let msg):
            if msg.isEmpty || msg.contains("đều bận") {
                return "Tất cả model của \(providerName) đều bận hoặc hết hạn mức. Đang dùng AI Neural Engine cục bộ."
            }
            return "Các model \(providerName) đều bận: \(msg)"
        }
    }
}

// MARK: - GeminiService

public final class GeminiService: ObservableObject {
    public static let shared = GeminiService()

    public var onActiveKeyConfigured: ((Bool) -> Void)?
    private let profilesStorageKey = "ai_cloud_connection_profiles_v2026"

    @Published public var selectedProvider: AICloudProvider = .googleGemini {
        didSet {
            UserDefaults.standard.set(selectedProvider.rawValue, forKey: "ai_selected_provider_2026")
        }
    }

    @Published public var customEndpointURL: String = "" {
        didSet {
            UserDefaults.standard.set(customEndpointURL, forKey: "ai_custom_endpoint_url_2026")
        }
    }

    @Published public var savedProfiles: [AIConnectionProfile] = []
    @Published public var activeProfileID: UUID? = nil {
        didSet {
            if let id = activeProfileID {
                UserDefaults.standard.set(id.uuidString, forKey: "ai_active_profile_id_2026")
            } else {
                UserDefaults.standard.removeObject(forKey: "ai_active_profile_id_2026")
            }
        }
    }

    @Published public var discoveredModels: [String] = []
    @Published public var discoveredModelDescriptions: [String: String] = [:]
    @Published public var isFetchingModels: Bool = false

    // Legacy unreachable compile-compatibility stub for SHA-256-locked CameraViewModel slice (AI Video Director UI removed)
    public final class VideoCinematographyRequest {
        public func cancel() {}
    }

    @discardableResult
    public func analyzeVideoCinematography(
        image: CGImage,
        sceneContext: DetectedSceneType? = nil,
        subjectRect: CGRect? = nil,
        faceRects: [CGRect] = [],
        lookingDirection: CGVector = .zero,
        completion: @escaping (Result<AIVideoDirectorGuidance, GeminiError>) -> Void
    ) -> VideoCinematographyRequest {
        return VideoCinematographyRequest()
    }

    public static func generateLocalVideoGuidance(
        sceneContext: DetectedSceneType? = nil,
        subjectRect: CGRect? = nil,
        faceRects: [CGRect] = [],
        lookingDirection: CGVector = .zero
    ) -> AIVideoDirectorGuidance {
        AIVideoDirectorGuidance(shotStyleTitle: "", movementDirectionDescription: "", suggestedPacingSeconds: 0, waypoints: [], suggestedZoom: 1.0, directorTip: "", modelUsed: "")
    }

    private func keychainKeyForProvider(_ provider: AICloudProvider, profileID: UUID? = nil) -> String {
        if let pid = profileID {
            return "ai_profile_key_\(pid.uuidString)"
        }
        if provider == .openRouter {
            return "openrouter_api_key"
        }
        return "ai_provider_key_\(provider.rawValue)"
    }

    // Persistent API Key (Secure Keychain with Multi-Provider & Profile support)
    public var apiKey: String {
        get {
            if let pid = activeProfileID,
               let profileVal = KeychainHelper.standard.read(forKey: keychainKeyForProvider(selectedProvider, profileID: pid))?.trimmingCharacters(in: .whitespacesAndNewlines),
               !profileVal.isEmpty {
                return profileVal
            }
            if let provVal = KeychainHelper.standard.read(forKey: keychainKeyForProvider(selectedProvider))?.trimmingCharacters(in: .whitespacesAndNewlines),
               !provVal.isEmpty {
                return provVal
            }
            if selectedProvider == .openRouter {
                if let keychainVal = KeychainHelper.standard.read(forKey: "openrouter_api_key")?.trimmingCharacters(in: .whitespacesAndNewlines), !keychainVal.isEmpty {
                    return keychainVal
                }
                if let legacyKey = UserDefaults.standard.string(forKey: "openrouter_api_key")?.trimmingCharacters(in: .whitespacesAndNewlines), !legacyKey.isEmpty {
                    KeychainHelper.standard.save(legacyKey, forKey: "openrouter_api_key")
                    UserDefaults.standard.removeObject(forKey: "openrouter_api_key")
                    return legacyKey
                }
            } else if selectedProvider == .googleGemini {
                if let keychainVal = KeychainHelper.standard.read(forKey: "gemini_api_key")?.trimmingCharacters(in: .whitespacesAndNewlines), !keychainVal.isEmpty {
                    return keychainVal
                }
                if let legacyKey = UserDefaults.standard.string(forKey: "gemini_api_key")?.trimmingCharacters(in: .whitespacesAndNewlines), !legacyKey.isEmpty {
                    KeychainHelper.standard.save(legacyKey, forKey: "ai_provider_key_google_gemini")
                    UserDefaults.standard.removeObject(forKey: "gemini_api_key")
                    return legacyKey
                }
            }
            return ""
        }
        set {
            let clean = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.isEmpty {
                KeychainHelper.standard.delete(forKey: keychainKeyForProvider(selectedProvider, profileID: activeProfileID))
                KeychainHelper.standard.delete(forKey: keychainKeyForProvider(selectedProvider))
                if selectedProvider == .openRouter {
                    KeychainHelper.standard.delete(forKey: "openrouter_api_key")
                } else if selectedProvider == .googleGemini {
                    KeychainHelper.standard.delete(forKey: "gemini_api_key")
                }
                onActiveKeyConfigured?(hasAPIKey)
            } else {
                if selectedProvider != .pollinations && selectedProvider != .custom {
                    if let detected = AICloudProvider.detectProvider(fromKey: clean), detected != selectedProvider {
                        selectedProvider = detected
                    }
                }
                KeychainHelper.standard.save(clean, forKey: keychainKeyForProvider(selectedProvider, profileID: activeProfileID))
                KeychainHelper.standard.save(clean, forKey: keychainKeyForProvider(selectedProvider))
                if selectedProvider == .openRouter {
                    KeychainHelper.standard.save(clean, forKey: "openrouter_api_key")
                } else if selectedProvider == .googleGemini {
                    KeychainHelper.standard.save(clean, forKey: "gemini_api_key")
                }
                onActiveKeyConfigured?(true)
            }
            UserDefaults.standard.removeObject(forKey: "openrouter_api_key")
            UserDefaults.standard.removeObject(forKey: "gemini_api_key")
            objectWillChange.send()
        }
    }

    public var hasAPIKey: Bool {
        return !apiKey.isEmpty
    }

    /// Returns any configured API key for a specific `AICloudProvider` from Keychain (active selection,
    /// saved profile for that provider, or provider-level key) even when another provider is currently active.
    public func apiKey(for provider: AICloudProvider) -> String {
        if selectedProvider == provider {
            let active = apiKey
            if !active.isEmpty { return active }
        }
        for profile in savedProfiles where profile.provider == provider {
            if let key = KeychainHelper.standard.read(forKey: keychainKeyForProvider(provider, profileID: profile.id))?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !key.isEmpty {
                return key
            }
        }
        if let provVal = KeychainHelper.standard.read(forKey: keychainKeyForProvider(provider))?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !provVal.isEmpty {
            return provVal
        }
        if provider == .googleGemini,
           let legacy = KeychainHelper.standard.read(forKey: "gemini_api_key")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !legacy.isEmpty {
            return legacy
        }
        if provider == .openRouter,
           let legacy = KeychainHelper.standard.read(forKey: "openrouter_api_key")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !legacy.isEmpty {
            return legacy
        }
        return ""
    }

    /// Returns any configured Google AI Studio (Gemini) API key from Keychain.
    public func googleGeminiAPIKey() -> String {
        apiKey(for: .googleGemini)
    }

    /// True if the user has configured at least one provider capable of AI photo sharpening / brush editing.
    public var hasImageEditProviderKey: Bool {
        !apiKey(for: .pollinations).isEmpty ||
        !apiKey(for: .googleGemini).isEmpty ||
        !apiKey(for: .openRouter).isEmpty
    }

    public var activeEndpointURLString: String {
        let custom = customEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            if custom.hasSuffix("/chat/completions") || custom.hasSuffix("/messages") {
                return custom
            }
            return custom.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/chat/completions"
        }
        return selectedProvider.defaultChatCompletionsURL
    }

    public var activeModelID: String {
        let custom = customModelName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            if selectedProvider == .groq && (custom == "llama-3.2-11b-vision-preview" || custom == "llama-3.2-90b-vision-preview") {
                return "qwen/qwen3.8-27b"
            }
            return custom
        }
        if selectedProvider == .pollinations {
            return selectedModel.technicalModelID
        }
        let raw = selectedModel.technicalModelID
        if selectedProvider == .googleGemini {
            var clean = raw
            if clean.hasPrefix("models/") {
                clean = String(clean.dropFirst("models/".count))
            }
            if clean.hasPrefix("google/") {
                clean = String(clean.dropFirst("google/".count))
            }
            clean = clean.replacingOccurrences(of: ":free", with: "")
            let lower = clean.lowercased()
            if lower.contains("1.5") || lower.contains("2.0") || lower.contains("2.5") ||
               lower.contains("argon") || lower.contains("neon") || lower.contains("carbon") ||
               lower.contains("preview") || lower.contains("pro") || lower == "gemini-flash-latest" ||
               lower == "gemini-3.5-flash" || lower == "gemini-3.7-flash" || lower.contains("gemma") ||
               lower == "auto" || lower.isEmpty {
                clean = "gemini-3.5-flash-lite"
            }
            return clean
        }
        if selectedProvider == .groq {
            if raw == "llama-3.2-11b-vision-preview" || raw == "llama-3.2-90b-vision-preview" || raw == "auto" {
                return "qwen/qwen3.8-27b"
            }
            if raw.hasPrefix("groq/") {
                return String(raw.dropFirst("groq/".count)).replacingOccurrences(of: ":free", with: "")
            }
            return raw.replacingOccurrences(of: ":free", with: "")
        }
        if selectedProvider != .openRouter && raw.contains("/") {
            let parts = raw.split(separator: "/")
            if parts.count == 2 {
                return String(parts[1]).replacingOccurrences(of: ":free", with: "")
            }
        }
        return raw
    }

    public func addOrUpdateProfile(label: String, provider: AICloudProvider, apiKey: String, customEndpoint: String, modelID: String) {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return }
        let suffix = String(trimmedKey.suffix(4))
        let prefix = String(trimmedKey.prefix(min(6, trimmedKey.count)))
        let preview = "\(prefix)••••\(suffix)"
        let cleanEndpoint = customEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanModel = modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? provider.defaultModelID : modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "\(provider.shortBadge) (\(cleanModel))" : label.trimmingCharacters(in: .whitespacesAndNewlines)

        let existingIndex = savedProfiles.firstIndex { existing in
            existing.provider == provider &&
            existing.customEndpoint == cleanEndpoint &&
            (existing.modelID == cleanModel || existing.label == cleanLabel)
        }
        let targetID = existingIndex.map { savedProfiles[$0].id } ?? UUID()
        let profile = AIConnectionProfile(
            id: targetID,
            label: cleanLabel,
            provider: provider,
            customEndpoint: cleanEndpoint,
            modelID: cleanModel,
            apiKeyPreview: preview
        )
        KeychainHelper.standard.save(trimmedKey, forKey: keychainKeyForProvider(provider, profileID: profile.id))
        KeychainHelper.standard.save(trimmedKey, forKey: keychainKeyForProvider(provider))
        if provider == .openRouter {
            KeychainHelper.standard.save(trimmedKey, forKey: "openrouter_api_key")
        } else if provider == .googleGemini {
            KeychainHelper.standard.save(trimmedKey, forKey: "gemini_api_key")
        }
        if let idx = existingIndex {
            savedProfiles.remove(at: idx)
        }
        savedProfiles.insert(profile, at: 0)
        saveProfiles()
        activateProfile(profile)
    }

    public func activateProfile(_ profile: AIConnectionProfile) {
        activeProfileID = profile.id
        selectedProvider = profile.provider
        customEndpointURL = profile.customEndpoint
        if let known = AIVisionModel(rawValue: profile.modelID) {
            selectedModel = known
            customModelName = ""
        } else {
            customModelName = profile.modelID
        }
        onActiveKeyConfigured?(hasAPIKey)
        objectWillChange.send()
    }

    public func deleteProfile(_ profile: AIConnectionProfile) {
        KeychainHelper.standard.delete(forKey: keychainKeyForProvider(profile.provider, profileID: profile.id))
        savedProfiles.removeAll { $0.id == profile.id }

        // Đồng bộ hoặc xóa sạch khóa cấp provider trong Keychain để không gửi lại API key đã xóa
        let remainingSameProvider = savedProfiles.first { $0.provider == profile.provider }
        if let fallback = remainingSameProvider,
           let fallbackKey = KeychainHelper.standard.read(forKey: keychainKeyForProvider(fallback.provider, profileID: fallback.id))?.trimmingCharacters(in: .whitespacesAndNewlines),
           !fallbackKey.isEmpty {
            KeychainHelper.standard.save(fallbackKey, forKey: keychainKeyForProvider(profile.provider))
            if profile.provider == .openRouter {
                KeychainHelper.standard.save(fallbackKey, forKey: "openrouter_api_key")
            } else if profile.provider == .googleGemini {
                KeychainHelper.standard.save(fallbackKey, forKey: "gemini_api_key")
            }
        } else {
            KeychainHelper.standard.delete(forKey: keychainKeyForProvider(profile.provider))
            if profile.provider == .openRouter {
                KeychainHelper.standard.delete(forKey: "openrouter_api_key")
                UserDefaults.standard.removeObject(forKey: "openrouter_api_key")
            } else if profile.provider == .googleGemini {
                KeychainHelper.standard.delete(forKey: "gemini_api_key")
                UserDefaults.standard.removeObject(forKey: "gemini_api_key")
            }
        }

        if activeProfileID == profile.id {
            activeProfileID = savedProfiles.first?.id
            if let first = savedProfiles.first {
                activateProfile(first)
            }
        }
        saveProfiles()
        onActiveKeyConfigured?(hasAPIKey)
        objectWillChange.send()
    }

    private func loadProfiles() {
        guard let data = UserDefaults.standard.data(forKey: profilesStorageKey),
              let decoded = try? JSONDecoder().decode([AIConnectionProfile].self, from: data) else { return }
        self.savedProfiles = decoded
    }

    private func saveProfiles() {
        if let data = try? JSONEncoder().encode(savedProfiles) {
            UserDefaults.standard.set(data, forKey: profilesStorageKey)
        }
    }

    // MARK: - HTTP Request Headers Configuration
    private func configureHeaders(for request: inout URLRequest, key: String) {
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard !key.isEmpty else { return }

        switch selectedProvider {
        case .googleGemini:
            // Google AI Studio expects x-goog-api-key (and/or ?key= query parameter).
            // NEVER set "Authorization: Bearer" because Google evaluates it as an OAuth2 token and rejects API keys with HTTP 401.
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        case .anthropic:
            // Anthropic expects x-api-key and anthropic-version
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        case .openRouter:
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            request.setValue("https://alignai.studio", forHTTPHeaderField: "HTTP-Referer")
            request.setValue("AlignAI Studio", forHTTPHeaderField: "X-Title")
        case .pollinations, .groq, .openAI, .deepSeek, .xAI, .custom:
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
    }

    public func fetchAvailableModels() async -> (Bool, String) {
        let key = apiKey
        var modelsURLStr = selectedProvider.defaultModelsURL
        let customBase = customEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !customBase.isEmpty {
            let normalized = customBase
                .replacingOccurrences(of: "/chat/completions", with: "")
                .replacingOccurrences(of: "/messages", with: "")
                .replacingOccurrences(of: "/interactions", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            modelsURLStr = normalized + "/models"
        }
        if selectedProvider == .googleGemini {
            if var components = URLComponents(string: modelsURLStr) {
                var items = components.queryItems ?? []
                if !items.contains(where: { $0.name == "pageSize" }) {
                    items.append(URLQueryItem(name: "pageSize", value: "200"))
                }
                if !key.isEmpty && !items.contains(where: { $0.name == "key" }) {
                    items.append(URLQueryItem(name: "key", value: key))
                }
                components.queryItems = items
                if let u = components.url {
                    modelsURLStr = u.absoluteString
                }
            }
        }
        guard let url = URL(string: modelsURLStr) else {
            return (false, "URL danh sách model không hợp lệ")
        }

        await MainActor.run { self.isFetchingModels = true }
        defer { Task { @MainActor in self.isFetchingModels = false } }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 10.0
        configureHeaders(for: &request, key: key)

        do {
            let (data, response) = try await urlSession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                return (false, "HTTP \(code) khi tải danh sách model")
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return (false, "Định dạng danh sách model không khớp")
            }
            var ids: [String] = []
            var descriptions: [String: String] = [:]
            if let arr = json["data"] as? [[String: Any]] {
                for item in arr {
                    guard let id = item["id"] as? String else { continue }
                    ids.append(id)
                    if let name = item["name"] as? String, !name.isEmpty {
                        descriptions[id] = name
                    }
                }
            } else if let modelsArr = json["models"] as? [[String: Any]] {
                for m in modelsArr {
                    guard let rawName = m["name"] as? String else { continue }
                    let id = rawName.replacingOccurrences(of: "models/", with: "")
                    let lower = id.lowercased()
                    // Chỉ giữ các model Gemini 2026 GA/Evergreen miễn phí hỗ trợ phân tích ảnh ổn định; loại bỏ toàn bộ model khai tử, trả phí (pro/neon/carbon), lỗi 404 (argon), preview ngắn hạn và non-vision
                    if selectedProvider == .googleGemini {
                        if lower.contains("embedding") || lower.contains("aqa") || lower.contains("imagen") ||
                           lower.contains("veo") || lower.contains("tts") || lower.contains("whisper") ||
                           lower.contains("transcribe") || lower.contains("deep-research") || lower.contains("lyria") ||
                           lower.contains("omni") || lower.contains("banana") || lower.contains("computer-use") ||
                           lower.contains("robotics") || lower.contains("image") || lower.contains("preview") ||
                           lower.contains("pro") || lower.contains("argon") || lower.contains("neon") ||
                           lower.contains("carbon") || lower.contains("gemma") || lower == "gemini-flash-latest" ||
                           lower == "gemini-3.5-flash" || lower == "gemini-3.7-flash" ||
                           lower.hasPrefix("gemini-2.5") || lower.hasPrefix("gemini-2.0") || lower.hasPrefix("gemini-1.5") {
                            continue
                        }
                    } else if lower.contains("embedding") || lower.contains("aqa") || lower.contains("imagen") || lower.contains("veo") || lower.contains("tts") || lower.contains("whisper") {
                        continue
                    }
                    if let methods = m["supportedGenerationMethods"] as? [String], !methods.isEmpty {
                        let supportsGen = methods.contains("generateContent") || methods.contains("createInteraction") || methods.contains("streamGenerateContent")
                        if !supportsGen { continue }
                    }
                    ids.append(id)
                    if let displayName = m["displayName"] as? String, !displayName.isEmpty {
                        descriptions[id] = displayName
                    }
                }
            }
            if selectedProvider == .googleGemini {
                let builtInGemini = [
                    "gemini-3.5-flash-lite",
                    "gemini-flash-lite-latest",
                    "gemini-3.1-flash-lite",
                    "gemini-3.6-flash",
                    "gemini-3.8-flash",
                    "gemini-4-hydrogen"
                ]
                for b in builtInGemini where !ids.contains(b) {
                    ids.append(b)
                }
            }
            guard !ids.isEmpty else {
                return (false, "Không tìm thấy model nào từ danh sách trả về")
            }
            let prioritized = ids.sorted { a, b in
                let al = a.lowercased(), bl = b.lowercased()
                func rank(_ s: String) -> Int {
                    if s.contains("flash-lite") || s.contains("lite") { return 0 }
                    if s.hasPrefix("gemini-3.5") { return 1 }
                    if s.hasPrefix("gemini-3.1") || s.hasPrefix("gemini-3") { return 2 }
                    if s.contains("gemma-4") || s.contains("gemma-3") { return 3 }
                    if s.hasPrefix("gemini-3.8") || s.hasPrefix("gemini-4") { return 4 }
                    if s.hasPrefix("gemini-2.5") || s.hasPrefix("gemini-2.0") || s.hasPrefix("gemini-1.5") { return 10 }
                    if s.contains("vl") || s.contains("gpt-5") || s.contains("gpt-4") || s.contains("claude") || s.contains("vision") || s.contains("llama-4") || s.contains("grok") { return 5 }
                    return 6
                }
                let ra = rank(al), rb = rank(bl)
                if ra != rb { return ra < rb }
                return a < b
            }
            var seen = Set<String>()
            let uniqueCapped = prioritized.filter { seen.insert($0).inserted }.prefix(200)
            let capped = Array(uniqueCapped)
            let finalDescriptions = descriptions
            await MainActor.run {
                self.discoveredModels = capped
                self.discoveredModelDescriptions = finalDescriptions
            }
            return (true, "Đã tải \(capped.count) model từ \(selectedProvider.shortBadge) API")
        } catch {
            return (false, "Lỗi tải model: \(error.localizedDescription)")
        }
    }

    public var cloudAnalysisDeadline: TimeInterval {
        if selectedProvider == .pollinations { return 25.0 }
        let custom = customModelName.lowercased()
        if custom.contains("qwen") || custom.contains("72b") || custom.contains("73b") || custom.hasSuffix(":free") || custom == "openrouter/free" {
            return 38.0
        }
        switch selectedModel {
        case .freeVision, .gemini25FlashFree, .qwen25VL72BFree, .qwen25VL72B, .qwen25VL32BFree, .qwen3VLFree, .llama4MaverickFree:
            return 38.0
        default:
            return selectedProvider == .openRouter ? 35.0 : 20.0
        }
    }

    // Selected Model Setting (Per-Provider Memory with Automatic Validation)
    public var selectedModel: AIVisionModel {
        get {
            let providerKey = "gemini_selected_model_\(selectedProvider.rawValue)"
            let saved = UserDefaults.standard.string(forKey: providerKey)
                ?? UserDefaults.standard.string(forKey: "gemini_selected_model")
            guard let saved else {
                return AIVisionModel.defaultModel(for: selectedProvider)
            }
            if let model = AIVisionModel(rawValue: saved) {
                if selectedProvider == .groq && (model == .groqLlama32_11BDirect || model == .groqLlama32_90BDirect) {
                    return .groqQwen38
                }
                if selectedProvider == .googleGemini && (model.rawValue.contains("2.5") || model.rawValue.contains("2.0") || model.rawValue.contains("1.5")) {
                    return .gemini35FlashLiteDirect
                }
                let allowed = AIVisionModel.models(for: selectedProvider)
                if !allowed.contains(model) {
                    return AIVisionModel.defaultModel(for: selectedProvider)
                }
                return model
            }
            return AIVisionModel.defaultModel(for: selectedProvider)
        }
        set {
            let providerKey = "gemini_selected_model_\(selectedProvider.rawValue)"
            UserDefaults.standard.set(newValue.rawValue, forKey: providerKey)
            UserDefaults.standard.set(newValue.rawValue, forKey: "gemini_selected_model")
            objectWillChange.send()
        }
    }

    // Custom Model Name (if specified)
    public var customModelName: String {
        get { (UserDefaults.standard.string(forKey: "gemini_custom_model_name") ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        set {
            UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "gemini_custom_model_name")
            objectWillChange.send()
        }
    }

    // Live Inspection Observables
    @Published public private(set) var lastLatencyMs: Int = 0
    @Published public private(set) var lastModelUsed: String = ""
    @Published public private(set) var lastExplanation: String = ""

    private let urlSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        return URLSession(configuration: config)
    }()

    public init() {
        let defaults = UserDefaults.standard
        if let savedProv = defaults.string(forKey: "ai_selected_provider_2026"),
           let prov = AICloudProvider(rawValue: savedProv) {
            self.selectedProvider = prov
        }
        if let savedEndpoint = defaults.string(forKey: "ai_custom_endpoint_url_2026") {
            self.customEndpointURL = savedEndpoint
        }
        loadProfiles()
        if let idStr = defaults.string(forKey: "ai_active_profile_id_2026"),
           let uuid = UUID(uuidString: idStr) {
            self.activeProfileID = uuid
        }
        // Di trú 1 lần sang mặc định Google Gemini nếu nhà cung cấp cũ chưa có khóa API lưu sẵn
        if defaults.object(forKey: "hasMigratedGeminiDefault_v808") == nil {
            defaults.set(true, forKey: "hasMigratedGeminiDefault_v808")
            if self.selectedProvider != .googleGemini && !self.hasAPIKey {
                self.selectedProvider = .googleGemini
                defaults.set(AICloudProvider.googleGemini.rawValue, forKey: "ai_selected_provider_2026")
            }
        }
    }

    // MARK: - Test API Key Connection (Fast Multi-Model Ping & Auto-Discovery)

    public func testAPIKey() async -> (Bool, String) {
        await withCheckedContinuation { continuation in
            testAPIKey { success, message in
                continuation.resume(returning: (success, message))
            }
        }
    }

    public func testAPIKey(completion: @escaping (Bool, String) -> Void) {
        let key = apiKey
        guard !key.isEmpty else {
            completion(false, "API Key cho \(selectedProvider.displayName) đang trống. Hãy nhập hoặc dán API Key.")
            return
        }

        let testCandidates = AIVisionModel.fallbackChain(selected: selectedModel, customModelName: customModelName, provider: selectedProvider)
        guard !testCandidates.isEmpty else {
            completion(false, "Không tìm thấy model phù hợp.")
            return
        }

        // Thử model chính trước, tự dự phòng tối đa 3 model trong chuỗi nếu model đầu bảo trì (404/503)
        testModelCandidate(candidates: Array(testCandidates.prefix(3)), index: 0, key: key, completion: completion)
    }

    private func testModelCandidate(
        candidates: [String],
        index: Int,
        key: String,
        forceGenerateContent: Bool = false,
        completion: @escaping (Bool, String) -> Void
    ) {
        guard index < candidates.count else {
            completion(false, "Đã thử các model của \(selectedProvider.displayName) nhưng kết nối không thành công. Hãy kiểm tra API key hoặc hạn mức của tài khoản.")
            return
        }

        let testModel = candidates[index]
        let useInteractions = selectedProvider == .googleGemini && Self.usesInteractionsEndpoint(for: testModel) && !forceGenerateContent
        guard let url = buildURL(for: testModel, key: key, forceGenerateContent: forceGenerateContent) else {
            completion(false, "URL không hợp lệ.")
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        if testModel.hasSuffix(":free") || testModel == "openrouter/free" {
            request.timeoutInterval = 45
        }
        configureHeaders(for: &request, key: key)

        let body: [String: Any]
        if selectedProvider == .googleGemini {
            var genConfig: [String: Any] = [
                "maxOutputTokens": 16
            ]
            if let lvl = Self.thinkingLevel(for: testModel) {
                genConfig["thinkingConfig"] = ["thinkingLevel": lvl]
            }
            body = [
                "contents": [
                    [
                        "parts": [
                            ["text": "Hi"]
                        ]
                    ]
                ],
                "generationConfig": genConfig
            ]
        } else {
            body = [
                "model": testModel,
                "messages": [
                    ["role": "user", "content": "Hi"]
                ],
                "max_tokens": 10
            ]
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        let startTime = CACurrentMediaTime()
        urlSession.dataTask(with: request) { [weak self] data, response, error in
            guard let self = self else { return }
            let latency = Int((CACurrentMediaTime() - startTime) * 1000)

            if let error = error {
                DispatchQueue.main.async { completion(false, "Lỗi mạng: \(error.localizedDescription)") }
                return
            }

            guard let data = data, let http = response as? HTTPURLResponse else {
                DispatchQueue.main.async { completion(false, "Không nhận được phản hồi từ \(self.selectedProvider.displayName).") }
                return
            }

            if (200...299).contains(http.statusCode) {
                DispatchQueue.main.async {
                    self.lastModelUsed = testModel
                    self.lastLatencyMs = latency
                    completion(true, "✅ Kết nối thành công! [\(self.selectedProvider.displayName)] Đang dùng: \(testModel) (Độ trễ: \(latency)ms)")
                }
            } else if useInteractions && (http.statusCode == 404 || http.statusCode == 400) {
                self.testModelCandidate(candidates: candidates, index: index, key: key, forceGenerateContent: true, completion: completion)
            } else if http.statusCode == 429,
                      testModel.hasSuffix(":free") || testModel == "openrouter/free" {
                DispatchQueue.main.async {
                    completion(false, "❌ \(self.selectedProvider.displayName) đang giới hạn lượt miễn phí. Kiểm tra này cũng tính là một yêu cầu API.")
                }
            } else if http.statusCode == 404 || http.statusCode == 429 || http.statusCode == 503 || http.statusCode == 502 {
                self.testModelCandidate(candidates: candidates, index: index + 1, key: key, completion: completion)
            } else {
                let msg = Self.extractErrorMessage(from: data) ?? "HTTP \(http.statusCode)"
                DispatchQueue.main.async { completion(false, "❌ Lỗi \(self.selectedProvider.displayName) (\(http.statusCode)): \(msg)") }
            }
        }.resume()
    }

    // MARK: - Color Metrics & Scene Lighting Extraction
    public static func extractColorMetrics(from image: CGImage) -> ImageColorMetrics {
        let width = 48
        let height = 48
        var rawBytes = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = CGContext(
            data: &rawBytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )
        context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        var totalR: Float = 0
        var totalG: Float = 0
        var totalB: Float = 0
        var totalLuma: Float = 0
        var totalLumaSq: Float = 0

        let totalPixels = Float(width * height)
        let inv255: Float = 1.0 / 255.0
        for i in 0..<(width * height) {
            let offset = i * 4
            let r = Float(rawBytes[offset]) * inv255
            let g = Float(rawBytes[offset + 1]) * inv255
            let b = Float(rawBytes[offset + 2]) * inv255
            let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            totalR += r
            totalG += g
            totalB += b
            totalLuma += luma
            totalLumaSq += luma * luma
        }

        let avgR = totalR / totalPixels
        let avgG = totalG / totalPixels
        let avgB = totalB / totalPixels
        let avgLuma = totalLuma / totalPixels

        let warmthCast = (avgR - avgB) / max(0.01, (avgR + avgB))
        let tintCast = (avgG - (avgR + avgB) * 0.5) / max(0.01, avgG)

        let variance = max(0, (totalLumaSq / totalPixels) - (avgLuma * avgLuma))
        let contrastScore = sqrt(variance)

        let summary: String
        if avgLuma < 0.25 {
            summary = "Thiếu sáng / Chụp đêm (Low-light)"
        } else if avgLuma > 0.75 {
            summary = "Thừa sáng / Chói nắng (Overexposed)"
        } else if contrastScore > 0.28 {
            summary = "Tương phản mạnh / Ngược sáng (High Contrast / Backlit)"
        } else if warmthCast > 0.25 {
            summary = "Ám vàng / Ánh sáng ấm hoàng hôn hoặc đèn sợi đốt (Warm Cast)"
        } else if warmthCast < -0.25 {
            summary = "Ám xanh / Ánh sáng lạnh hoặc bóng râm (Cool Cast)"
        } else {
            summary = "Ánh sáng tự nhiên cân bằng (Balanced Daylight)"
        }

        return ImageColorMetrics(
            averageLuma: avgLuma,
            avgRed: avgR,
            avgGreen: avgG,
            avgBlue: avgB,
            warmthCast: warmthCast,
            tintCast: tintCast,
            contrastScore: contrastScore,
            lightingSummary: summary
        )
    }

    // MARK: - Clean High-Clarity Image Preparation for Cloud AI Vision (Zero Grid/Coordinate Overlays)
    public static func prepareImageForAnalysis(
        _ image: CGImage,
        maxDimension: CGFloat = 1280,
        compressionQuality: CGFloat = 0.85
    ) -> Data? {
        let net = NetworkMonitor.shared.checkConnection()
        let effectiveMaxDimension: CGFloat
        let effectiveQuality: CGFloat
        if !net.isConnected || net.isCellular {
            effectiveMaxDimension = min(maxDimension, 1080)
            effectiveQuality = min(compressionQuality, 0.78)
        } else {
            effectiveMaxDimension = maxDimension
            effectiveQuality = compressionQuality
        }

        let originalWidth = CGFloat(image.width)
        let originalHeight = CGFloat(image.height)
        let maxOrig = max(originalWidth, originalHeight)

        let targetWidth: Int
        let targetHeight: Int
        if maxOrig > effectiveMaxDimension {
            let scale = effectiveMaxDimension / maxOrig
            targetWidth = max(1, Int(round(originalWidth * scale)))
            targetHeight = max(1, Int(round(originalHeight * scale)))
        } else {
            targetWidth = Int(originalWidth)
            targetHeight = Int(originalHeight)
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bytesPerRow = targetWidth * 4
        if let context = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) {
            context.interpolationQuality = .high
            // Render pure clean camera pixels with ZERO grid lines, crosses, or coordinate labels obstructing AI vision.
            context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))

            if let scaledCG = context.makeImage() {
                let data = NSMutableData()
                if let destination = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil) {
                    let options: [CFString: Any] = [
                        kCGImageDestinationLossyCompressionQuality: effectiveQuality
                    ]
                    CGImageDestinationAddImage(destination, scaledCG, options as CFDictionary)
                    if CGImageDestinationFinalize(destination) {
                        return data as Data
                    }
                }
                let uiImage = UIImage(cgImage: scaledCG)
                return uiImage.jpegData(compressionQuality: effectiveQuality)
            }
        }

        let uiImage = UIImage(cgImage: image)
        return uiImage.jpegData(compressionQuality: effectiveQuality)
    }

    /// Optimal fast thinking level per Gemini 2026 model family for low-latency camera framing.
    public static func thinkingLevel(for modelID: String) -> String? {
        let lower = modelID.lowercased()
        if lower.contains("gemma") { return nil }
        if lower.contains("flash-lite") || lower.contains("3.6-flash") {
            return "MINIMAL"
        }
        if lower.contains("3.8-flash") || lower.contains("gemini-4") {
            return "LOW"
        }
        return "LOW"
    }

    // MARK: - Local Neural/Hardware Color Recipe Fallback (Offline & Zero-Quota Safety)
    public static func generateLocalColorRecipe(from metrics: ImageColorMetrics, sceneType: DetectedSceneType) -> GeminiColorRecipe {
        let exposureBias: Float
        if metrics.averageLuma < 0.25 {
            exposureBias = min(0.60, max(0.20, (0.45 - metrics.averageLuma) * 1.5))
        } else if metrics.averageLuma > 0.72 {
            exposureBias = max(-0.55, min(-0.15, (0.60 - metrics.averageLuma) * 1.2))
        } else {
            exposureBias = 0.08
        }

        let warmthShift = -metrics.warmthCast * 0.30
        let tintShift = -metrics.tintCast * 0.20

        let shadowLift: Float = (metrics.contrastScore > 0.22 || metrics.averageLuma < 0.35) ? 0.10 : 0.04
        let highlightRoll: Float = (metrics.contrastScore > 0.22 || metrics.averageLuma > 0.65) ? 0.88 : 0.95

        let saturation: Float
        let contrast: Float
        let colorGrade: AIColorGrade

        switch sceneType {
        case .portrait:
            saturation = 1.04
            contrast = 1.02
            colorGrade = .softwarm
        case .landscape, .foliage, .water, .sky, .sunset:
            saturation = 1.10
            contrast = 1.06
            colorGrade = .vibrant
        case .street:
            saturation = 1.02
            contrast = 1.08
            colorGrade = .classic
        case .night:
            saturation = 1.05
            contrast = 1.04
            colorGrade = .moody
        default:
            saturation = 1.06
            contrast = 1.04
            colorGrade = .softwarm
        }

        let diagnosis = "AI Cục bộ: Tự động cân bằng sáng tối (\(String(format: "%+.2f", exposureBias))EV) & sắc độ cảm biến"

        return GeminiColorRecipe(
            temperatureK: 5500,
            saturation: saturation,
            contrast: contrast,
            shadowLift: shadowLift,
            highlightRoll: highlightRoll,
            grain: 0.0,
            vignette: 0.02,
            warmthShift: warmthShift,
            tintShift: tintShift,
            exposureBias: exposureBias,
            colorGrade: colorGrade,
            diagnosis: diagnosis
        )
    }

    // MARK: - Main Analysis Call with Intelligent Multi-Model Auto-Rotation

    public func analyzeForComposition(
        image: CGImage,
        sceneContext: DetectedSceneType? = nil,
        colorMetrics: ImageColorMetrics? = nil,
        subjectRect: CGRect? = nil,
        faceRects: [CGRect] = [],
        preferredRule: CompositionRule = .dynamicAI,
        includeColorGrading: Bool = false,
        completion: @escaping (Result<GeminiFramingResponse, GeminiError>) -> Void
    ) {
        let key = apiKey
        guard hasAPIKey else {
            completion(.failure(.noAPIKey))
            return
        }

        let chain = AIVisionModel.fallbackChain(selected: selectedModel, customModelName: customModelName, provider: selectedProvider)
        let startTime = CACurrentMediaTime()

        // Nén ảnh JPEG sắc nét 1280px (không vẽ bất kỳ lưới/chữ tọa độ nào đè lên ảnh) trên luồng nền
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            guard let jpegData = Self.prepareImageForAnalysis(image, maxDimension: 1280, compressionQuality: 0.85) else {
                DispatchQueue.main.async {
                    completion(.failure(.imageConversionFailed))
                }
                return
            }
            let base64Image = jpegData.base64EncodedString()
            let metrics = includeColorGrading ? (colorMetrics ?? Self.extractColorMetrics(from: image)) : nil
            let prompt = self.buildPrompt(
                colorMetrics: metrics,
                preferredRule: preferredRule,
                includeColorGrading: includeColorGrading
            )

            self.tryModelChain(
                chain: chain,
                index: 0,
                base64Image: base64Image,
                prompt: prompt,
                key: key,
                includeColorGrading: includeColorGrading,
                lastErrorMsg: "",
                startTime: startTime,
                completion: completion
            )
        }
    }

    public func analyzeSceneColorAndGrade(
        image: CGImage,
        sceneType: DetectedSceneType = .general,
        colorMetrics: ImageColorMetrics? = nil,
        completion: @escaping (Result<GeminiColorRecipe, GeminiError>) -> Void
    ) {
        let metrics = colorMetrics ?? Self.extractColorMetrics(from: image)
        analyzeForComposition(image: image, sceneContext: sceneType, colorMetrics: metrics, includeColorGrading: true) { result in
            switch result {
            case .success(let response):
                completion(.success(response.colorRecipe))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    // MARK: - Post-Capture AI Color & Preset Matcher (AI Color Director)
    public func analyzeAndSelectBestFilmPreset(
        image: CGImage,
        sceneContext: DetectedSceneType? = nil,
        colorMetrics: ImageColorMetrics? = nil,
        allowCloud: Bool = true,
        completion: @escaping (Result<(preset: FilmPreset, recipe: GeminiColorRecipe, explanation: String, latencyMs: Int), GeminiError>) -> Void
    ) {
        let metrics = colorMetrics ?? Self.extractColorMetrics(from: image)
        let effectiveScene = sceneContext ?? .general

        guard allowCloud && hasAPIKey else {
            // Offline mode or no API key: use local engine and scene intelligence.
            let localPreset = effectiveScene.recommendedFilter
            let localRecipe = Self.generateLocalColorRecipe(from: metrics, sceneType: effectiveScene)
            let explanation = "\(localPreset.displayName): Phù hợp bối cảnh \(effectiveScene.localizedName) (AI Cục bộ)"
            completion(.success((preset: localPreset, recipe: localRecipe, explanation: explanation, latencyMs: 25)))
            return
        }

        analyzeForComposition(image: image, sceneContext: effectiveScene, colorMetrics: metrics, includeColorGrading: true) { result in
            switch result {
            case .success(let framing):
                let preset = framing.recommendedPreset
                let explanation = framing.presetExplanation.isEmpty ? "\(preset.displayName): Phù hợp nhất với bối cảnh ánh sáng" : framing.presetExplanation
                completion(.success((preset: preset, recipe: framing.colorRecipe, explanation: explanation, latencyMs: framing.latencyMs)))
            case .failure:
                // Fallback gracefully to local intelligence
                let localPreset = effectiveScene.recommendedFilter
                let localRecipe = Self.generateLocalColorRecipe(from: metrics, sceneType: effectiveScene)
                let explanation = "\(localPreset.displayName): Phù hợp bối cảnh \(effectiveScene.localizedName) (AI Cục bộ)"
                completion(.success((preset: localPreset, recipe: localRecipe, explanation: explanation, latencyMs: 30)))
            }
        }
    }

    // MARK: - Dynamic Model Health & Circuit Breaker
    private static var modelHealthScores: [String: Double] = [:]
    private static var modelBackoffs: [String: Double] = [:]
    private static let healthLock = NSLock()

    public static func isModelHealthy(_ modelID: String) -> Bool {
        healthLock.lock()
        defer { healthLock.unlock() }
        let now = CACurrentMediaTime()
        if let backoffUntil = modelBackoffs[modelID], now < backoffUntil {
            return false
        }
        let score = modelHealthScores[modelID] ?? 1.0
        return score >= 0.3
    }

    public static func recordModelSuccess(_ modelID: String, latencyMs: Int) {
        healthLock.lock()
        defer { healthLock.unlock() }
        let current = modelHealthScores[modelID] ?? 1.0
        let latencyBonus = latencyMs < 2500 ? 0.2 : (latencyMs > 5000 ? -0.1 : 0.05)
        modelHealthScores[modelID] = min(1.0, current + latencyBonus)
        modelBackoffs.removeValue(forKey: modelID)
    }

    public static func recordModelFailure(_ modelID: String, statusCode: Int, errorMsg: String) {
        healthLock.lock()
        defer { healthLock.unlock() }
        let current = modelHealthScores[modelID] ?? 1.0
        modelHealthScores[modelID] = max(0.0, current - 0.4)
        let duration: Double
        if statusCode == 429 || statusCode == 503 {
            duration = 30.0
        } else if statusCode == 404 {
            duration = 300.0
        } else {
            duration = 15.0
        }
        modelBackoffs[modelID] = CACurrentMediaTime() + duration
    }

    private func tryModelChain(
        chain: [String],
        index: Int,
        base64Image: String,
        prompt: String,
        key: String,
        includeColorGrading: Bool,
        lastErrorMsg: String,
        startTime: Double,
        completion: @escaping (Result<GeminiFramingResponse, GeminiError>) -> Void
    ) {
        guard index < chain.count else {
            let finalMsg = lastErrorMsg.isEmpty ? "Tất cả model của \(selectedProvider.displayName) đều bận." : lastErrorMsg
            completion(.failure(.allModelsFailed(finalMsg)))
            return
        }

        let currentModelID = chain[index]

        // Fast circuit breaker: Nếu model hiện tại đang trong thời gian backoff và vẫn còn model khác dự phòng, ưu tiên nhảy tiếp ngay
        if !Self.isModelHealthy(currentModelID) && index + 1 < chain.count {
            CameraLogger.warning("GeminiService: Model \(currentModelID) đang trong thời gian backoff/suy giảm sức khỏe, tự động nhảy sang model kế tiếp", category: .ai)
            self.tryModelChain(
                chain: chain,
                index: index + 1,
                base64Image: base64Image,
                prompt: prompt,
                key: key,
                includeColorGrading: includeColorGrading,
                lastErrorMsg: lastErrorMsg,
                startTime: startTime,
                completion: completion
            )
            return
        }

        executeModelCall(
            modelID: currentModelID,
            base64Image: base64Image,
            prompt: prompt,
            key: key,
            includeColorGrading: includeColorGrading,
            hasFallback: index + 1 < chain.count,
            startTime: startTime
        ) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let response):
                let latencyMs = Int((CACurrentMediaTime() - startTime) * 1000)
                Self.recordModelSuccess(currentModelID, latencyMs: latencyMs)
                completion(.success(response))
            case .failure(let error):
                let statusCode: Int
                switch error {
                case .rateLimited: statusCode = 429
                case .invalidAPIKey: statusCode = 401
                case .insufficientCredits: statusCode = 402
                case .freeQuotaReached: statusCode = 429
                case .parseError: statusCode = 422
                case .invalidResponse: statusCode = 502
                case .invalidURL: statusCode = 404
                case .networkError: statusCode = 503
                case .noAPIKey: statusCode = 400
                case .imageConversionFailed: statusCode = 400
                case .allModelsFailed: statusCode = 503
                }
                Self.recordModelFailure(currentModelID, statusCode: statusCode, errorMsg: error.localizedDescription)
                CameraLogger.warning("GeminiService: Model \(currentModelID) thất bại (status: \(statusCode)): \(error.localizedDescription)", category: .ai)

                // Nếu là lỗi sai API Key hoàn toàn (401/403) và không còn model dự phòng khác
                if case .invalidAPIKey = error, index >= chain.count - 1 {
                    CameraLogger.error("GeminiService: Sai API Key cho \(self.selectedProvider.displayName)", category: .ai)
                    completion(.failure(error))
                    return
                }

                // Tự động chuyển sang model dự phòng tiếp theo trong chuỗi nếu còn model (hết quota 429, hết credit 402, lỗi model...)
                if index + 1 < chain.count {
                    let nextModel = chain[index + 1]
                    CameraLogger.info("GeminiService: Tự động chuyển fallback sang model: \(nextModel)", category: .ai)
                    self.tryModelChain(
                        chain: chain,
                        index: index + 1,
                        base64Image: base64Image,
                        prompt: prompt,
                        key: key,
                        includeColorGrading: includeColorGrading,
                        lastErrorMsg: error.localizedDescription,
                        startTime: startTime,
                        completion: completion
                    )
                } else {
                    CameraLogger.error("GeminiService: Toàn bộ model trong chuỗi đều không khả dụng", category: .ai)
                    completion(.failure(error))
                }
            }
        }
    }

    private func executeModelCall(
        modelID: String,
        base64Image: String,
        prompt: String,
        key: String,
        includeColorGrading: Bool,
        hasFallback: Bool = false,
        startTime: Double,
        forceGenerateContent: Bool = false,
        completion: @escaping (Result<GeminiFramingResponse, GeminiError>) -> Void
    ) {
        let useInteractions = selectedProvider == .googleGemini && Self.usesInteractionsEndpoint(for: modelID) && !forceGenerateContent
        guard let url = buildURL(for: modelID, key: key, forceGenerateContent: forceGenerateContent) else {
            completion(.failure(.invalidURL))
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        // Nếu còn model Flash-Lite dự phòng phía sau, rút timeout xuống 9s để xoay sang model khỏe ngay khi Google quá tải
        if selectedProvider == .googleGemini && hasFallback && modelID.lowercased().contains("flash-lite") {
            request.timeoutInterval = 9.0
        } else {
            request.timeoutInterval = 15.0
        }
        if modelID.hasSuffix(":free") || modelID == "openrouter/free" || modelID.contains("qwen") || modelID.contains("72b") || selectedProvider == .openRouter {
            request.timeoutInterval = 40.0
        }
        configureHeaders(for: &request, key: key)

        var requestBody: [String: Any]
        if selectedProvider == .googleGemini {
            var schemaProps: [String: Any] = [
                "hero_box_2d": [
                    "type": "ARRAY",
                    "items": ["type": "INTEGER"],
                    "description": "Tight 2D bounding box of the main story subject as [ymin, xmin, ymax, xmax] in 0..1000"
                ],
                "focal_point": [
                    "type": "ARRAY",
                    "items": ["type": "INTEGER"],
                    "description": "Primary visual anchor [y, x] in 0..1000 (dominant eye/face for people or pets, key focal anchor for objects/architecture/scenes)"
                ],
                "frame_anchor": [
                    "type": "ARRAY",
                    "items": ["type": "INTEGER"],
                    "description": "Desired artistic destination [y, x] in 80..920 where focal_point should sit in the final composed frame"
                ],
                "suggested_zoom": [
                    "type": "NUMBER",
                    "description": "Continuous optical zoom factor between 1.0 and 5.0"
                ],
                "composition_rule": [
                    "type": "STRING",
                    "description": "One of: golden_ratio, rule_of_thirds, center_symmetry, golden_spiral, leading_lines, negative_space, frame_in_frame, diagonal, looking_room"
                ],
                "scene_type": [
                    "type": "STRING",
                    "description": "One of: portrait, landscape, street, macro, architecture, night, pet, food, foliage, sky, water, general"
                ],
                "shot_scale": [
                    "type": "STRING",
                    "description": "One of: extreme_wide, wide, full_body, medium_portrait, close_up, macro"
                ],
                "explanation": [
                    "type": "STRING",
                    "description": "Concise 1-sentence Vietnamese explanation of subject, framing choice, and zoom"
                ]
            ]
            var requiredKeys = [
                "hero_box_2d", "focal_point", "frame_anchor", "suggested_zoom",
                "composition_rule", "scene_type", "shot_scale", "explanation"
            ]
            var propertyOrder = requiredKeys

            if includeColorGrading {
                schemaProps["lighting_scene"] = ["type": "STRING", "description": "normal, backlit, golden_hour, night, high_contrast, overcast, indoor_warm"]
                schemaProps["recommended_ev_bias"] = ["type": "NUMBER", "description": "EV exposure bias in [-1.5..1.5]"]
                schemaProps["recommended_preset"] = ["type": "STRING", "description": "Exact preset name from the film presets catalog"]
                schemaProps["preset_explanation"] = ["type": "STRING", "description": "Short Vietnamese reason for choosing this film preset"]
                schemaProps["color_recipe"] = [
                    "type": "OBJECT",
                    "properties": [
                        "exposure_ev": ["type": "NUMBER", "description": "Exposure delta in [-1.2, +1.2]; 0 = neutral"],
                        "contrast": ["type": "NUMBER", "description": "Contrast delta in [-0.35, +0.45]; 0 = neutral"],
                        "highlights": ["type": "NUMBER", "description": "Highlight recovery in [-0.75, +0.35]; negative saves bright areas"],
                        "shadows": ["type": "NUMBER", "description": "Shadow lift in [-0.25, +0.65]; positive opens dark areas"],
                        "warmth": ["type": "NUMBER", "description": "White-balance warmth shift in [-0.45, +0.45]; negative cools yellow cast, positive warms blue shade"],
                        "tint": ["type": "NUMBER", "description": "Green-magenta tint shift in [-0.30, +0.30]; negative greener, positive magenta"],
                        "saturation": ["type": "NUMBER", "description": "Saturation delta in [-0.30, +0.35]; 0 = neutral, protect skin"],
                        "vibrance": ["type": "NUMBER", "description": "Vibrance delta in [-0.20, +0.45]; lifts muted tones without clipping skin"],
                        "sharpness": ["type": "NUMBER", "description": "Crisp optical detail in [0.0, 0.45]"],
                        "vignette": ["type": "NUMBER", "description": "Subtle optical vignette in [0.0, 0.30]"],
                        "diagnosis": ["type": "STRING", "description": "Short Vietnamese summary (6-14 words) of exact lighting and color fix"]
                    ],
                    "required": ["exposure_ev", "contrast", "highlights", "shadows", "warmth", "tint", "saturation", "vibrance"]
                ]
                let colorKeys = ["lighting_scene", "recommended_ev_bias", "recommended_preset", "preset_explanation", "color_recipe"]
                requiredKeys.append(contentsOf: colorKeys)
                propertyOrder.append(contentsOf: colorKeys)
            }

            let structuredSchema: [String: Any] = [
                "type": "OBJECT",
                "properties": schemaProps,
                "propertyOrdering": propertyOrder,
                "required": requiredKeys
            ]

            var genConfig: [String: Any] = [
                "responseMimeType": "application/json",
                "responseSchema": structuredSchema,
                "mediaResolution": "MEDIA_RESOLUTION_MEDIUM",
                "temperature": 0.25,
                "topP": 0.90,
                "maxOutputTokens": includeColorGrading ? 768 : 512
            ]
            if let lvl = Self.thinkingLevel(for: modelID) {
                genConfig["thinkingConfig"] = ["thinkingLevel": lvl]
            }

            requestBody = [
                "contents": [
                    [
                        "parts": [
                            [
                                "inlineData": [
                                    "mimeType": "image/jpeg",
                                    "data": base64Image
                                ]
                            ],
                            [
                                "text": prompt
                            ]
                        ]
                    ]
                ],
                "generationConfig": genConfig
            ]
        } else {
            requestBody = [
                "model": modelID,
                "messages": [
                    [
                        "role": "user",
                        "content": [
                            [
                                "type": "text",
                                "text": prompt
                            ],
                            [
                                "type": "image_url",
                                "image_url": [
                                    "url": "data:image/jpeg;base64,\(base64Image)"
                                ]
                            ]
                        ]
                    ]
                ],
                "temperature": 0.25,
                "top_p": 0.90,
                "max_tokens": includeColorGrading ? 700 : 320
            ]
            let lowerModel = modelID.lowercased()
            if (selectedProvider == .openAI || selectedProvider == .groq) &&
               (lowerModel.contains("gpt-") || lowerModel.contains("gemini-") || lowerModel.contains("o1") || lowerModel.contains("o3") || lowerModel.contains("o4") || lowerModel.contains("qwen")) {
                requestBody["response_format"] = ["type": "json_object"]
            }
            if selectedProvider == .openRouter {
                requestBody["reasoning"] = ["exclude": true]
            }
        }

        guard let bodyData = try? JSONSerialization.data(withJSONObject: requestBody) else {
            completion(.failure(.parseError("Không thể tạo JSON")))
            return
        }
        request.httpBody = bodyData

        urlSession.dataTask(with: request) { [weak self] data, response, error in
            guard let self = self else { return }
            let latency = Int((CACurrentMediaTime() - startTime) * 1000)

            if let error = error {
                DispatchQueue.main.async { completion(.failure(.networkError(error))) }
                return
            }

            guard let data = data else {
                DispatchQueue.main.async { completion(.failure(.invalidResponse)) }
                return
            }

            if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode != 200 {
                // If an Interactions API call returned 404 or 400 on this endpoint/key, automatically retry the same model on standard generateContent before rotating!
                if useInteractions && (httpResponse.statusCode == 404 || httpResponse.statusCode == 400) {
                    self.executeModelCall(
                        modelID: modelID,
                        base64Image: base64Image,
                        prompt: prompt,
                        key: key,
                        includeColorGrading: includeColorGrading,
                        hasFallback: hasFallback,
                        startTime: startTime,
                        forceGenerateContent: true,
                        completion: completion
                    )
                    return
                }

                let errorDetails = Self.extractErrorMessage(from: data) ?? "HTTP \(httpResponse.statusCode)"

                if httpResponse.statusCode == 401 || httpResponse.statusCode == 403 {
                    DispatchQueue.main.async { completion(.failure(.invalidAPIKey("\(self.selectedProvider.displayName): \(errorDetails)"))) }
                    return
                }
                if httpResponse.statusCode == 402 {
                    DispatchQueue.main.async { completion(.failure(.insufficientCredits)) }
                    return
                }
                if httpResponse.statusCode == 429 {
                    let error: GeminiError = (modelID.hasSuffix(":free") || modelID == "openrouter/free")
                        ? .freeQuotaReached : .rateLimited("\(modelID) hết quota (429)")
                    DispatchQueue.main.async { completion(.failure(error)) }
                    return
                }
                if httpResponse.statusCode == 404 || httpResponse.statusCode >= 500 {
                    DispatchQueue.main.async { completion(.failure(.rateLimited("\(modelID) không khả dụng (\(httpResponse.statusCode))"))) }
                    return
                }

                DispatchQueue.main.async {
                    completion(.failure(.parseError("\(modelID) [HTTP \(httpResponse.statusCode)]: \(errorDetails)")))
                }
                return
            }

            var responseText: String?

            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                // 1. Google Gemini Interactions API (steps -> model_output -> content -> text)
                if let steps = json["steps"] as? [[String: Any]] {
                    for step in steps {
                        if step["type"] as? String == "model_output",
                           let content = step["content"] as? [[String: Any]] {
                            for item in content {
                                if item["type"] as? String == "text", let text = item["text"] as? String, !text.isEmpty {
                                    responseText = text
                                    break
                                }
                            }
                        }
                    }
                }
                // 2. Google Gemini generateContent API (candidates -> content -> parts -> non-thought text)
                if responseText == nil, let candidates = json["candidates"] as? [[String: Any]],
                   let firstCand = candidates.first,
                   let content = firstCand["content"] as? [String: Any],
                   let parts = content["parts"] as? [[String: Any]] {
                    let nonThought = parts.compactMap { part -> String? in
                        if (part["thought"] as? Bool) == true { return nil }
                        return part["text"] as? String
                    }.joined()
                    responseText = nonThought.isEmpty ? parts.compactMap { $0["text"] as? String }.joined() : nonThought
                }
                // 3. OpenAI-compatible choices (OpenRouter, Groq, Pollinations, OpenAI, Anthropic, Custom)
                if responseText == nil, let choices = json["choices"] as? [[String: Any]],
                   let firstChoice = choices.first,
                   let message = firstChoice["message"] as? [String: Any] {
                    if let text = message["content"] as? String, !text.isEmpty {
                        responseText = text
                    } else if let contentArr = message["content"] as? [[String: Any]] {
                        responseText = contentArr.compactMap { $0["text"] as? String }.joined()
                    } else if let reasoning = message["reasoning_content"] as? String, !reasoning.isEmpty {
                        responseText = reasoning
                    }
                } else if responseText == nil, let content = json["content"] as? String, !content.isEmpty {
                    responseText = content
                } else if responseText == nil, let contentArr = json["content"] as? [[String: Any]] {
                    responseText = contentArr.compactMap { $0["text"] as? String }.joined()
                } else if responseText == nil, let text = json["text"] as? String, !text.isEmpty {
                    responseText = text
                }
            } else if let rawString = String(data: data, encoding: .utf8), !rawString.isEmpty {
                responseText = rawString
            }

            guard let text = responseText, !text.isEmpty else {
                CameraLogger.error("GeminiService: Không thể đọc content từ phản hồi của model \(modelID)", category: .ai)
                DispatchQueue.main.async { completion(.failure(.invalidResponse)) }
                return
            }

            // Attempt 0: Direct Structured Output Codable decoding (Guaranteed 100% precision for Interactions API)
            if let textData = text.data(using: .utf8),
               let structured = try? JSONDecoder().decode(GeminiStructuredFramingOutput.self, from: textData) {
                let result = structured.toFramingResponse(modelUsed: modelID, latencyMs: latency)
                DispatchQueue.main.async {
                    self.lastLatencyMs = latency
                    self.lastModelUsed = modelID
                    self.lastExplanation = result.explanation
                    completion(.success(result))
                }
                return
            }

            // Attempt 1: Self-healing JSON parsing
            if let parsed = Self.cleanAndParseJSON(from: text), Self.hasUsableFraming(parsed) {
                let result = Self.parseGeminiResponse(parsed, modelUsed: modelID, latencyMs: latency)
                DispatchQueue.main.async {
                    self.lastLatencyMs = latency
                    self.lastModelUsed = modelID
                    self.lastExplanation = result.explanation
                    completion(.success(result))
                }
                return
            }

            // Attempt 2: Regex extraction for any partially malformed JSON
            if let regexResult = Self.regexExtractFallbackFraming(from: text, modelUsed: modelID, latencyMs: latency) {
                DispatchQueue.main.async {
                    self.lastLatencyMs = latency
                    self.lastModelUsed = modelID
                    self.lastExplanation = regexResult.explanation
                    completion(.success(regexResult))
                }
                return
            }

            // Do not present a fabricated centre point as a successful cloud analysis.
            DispatchQueue.main.async {
                completion(.failure(.parseError("Model không trả về tọa độ chủ thể và zoom hợp lệ")))
            }
        }.resume()
    }

    // MARK: - Helpers

    public static func usesInteractionsEndpoint(for modelID: String) -> Bool {
        // Disabled: Google AI Studio API keys do not support /v1beta/interactions (hangs or times out).
        // All models use the universal, official, ultra-fast /v1beta/models/{model}:generateContent endpoint.
        return false
    }

    private func buildURL(for modelID: String, key: String, forceGenerateContent: Bool = false) -> URL? {
        var endpoint = activeEndpointURLString
        if selectedProvider == .googleGemini {
            let cleanModel = modelID.replacingOccurrences(of: "models/", with: "")
            let custom = customEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if custom.isEmpty {
                endpoint = "https://generativelanguage.googleapis.com/v1beta/models/\(cleanModel):generateContent"
            }
            if !key.isEmpty, var components = URLComponents(string: endpoint) {
                var queryItems = components.queryItems ?? []
                if !queryItems.contains(where: { $0.name == "key" }) {
                    queryItems.append(URLQueryItem(name: "key", value: key))
                }
                components.queryItems = queryItems
                return components.url
            }
        }
        return URL(string: endpoint)
    }

    private static func extractErrorMessage(from data: Data) -> String? {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let errorObj = json["error"] as? [String: Any], let msg = errorObj["message"] as? String {
                return msg
            }
            if let msg = json["message"] as? String {
                return msg
            }
        } else if let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]], let first = arr.first {
            if let errorObj = first["error"] as? [String: Any], let msg = errorObj["message"] as? String {
                return msg
            }
            if let msg = first["message"] as? String {
                return msg
            }
        }
        return nil
    }

    public static func hasUsableFraming(_ json: [String: Any]) -> Bool {
        var x = parseCGFloat(json["subject_x"], defaultVal: parseCGFloat(json["target_x"], defaultVal: .nan))
        var y = parseCGFloat(json["subject_y"], defaultVal: parseCGFloat(json["target_y"], defaultVal: .nan))

        if (!x.isFinite || !y.isFinite), let fp = json["focal_point"] as? [Any], fp.count >= 2 {
            let fy = parseCGFloat(fp[0], defaultVal: .nan)
            let fx = parseCGFloat(fp[1], defaultVal: .nan)
            if fx.isFinite && fy.isFinite {
                let scale: CGFloat = max(fx, fy) > 1.5 ? 1000.0 : 1.0
                x = fx / scale
                y = fy / scale
            }
        }

        if !x.isFinite || !y.isFinite {
            if let box = (json["hero_box_2d"] as? [Any]) ?? (json["subject_box_2d"] as? [Any]), box.count == 4 {
                let rawVals = box.map { parseCGFloat($0, defaultVal: 0) }
                let scale: CGFloat = (rawVals.max() ?? 0) > 1.5 ? 1000.0 : 1.0
                let ymin = rawVals[0] / scale
                let xmin = rawVals[1] / scale
                let ymax = rawVals[2] / scale
                let xmax = rawVals[3] / scale
                x = (xmin + xmax) * 0.5
                y = ymin + (ymax - ymin) * 0.38
            } else if let rect = json["sub_area_rect_norm"] as? [Any], rect.count == 4 {
                let rx = parseCGFloat(rect[0], defaultVal: 0)
                let ry = parseCGFloat(rect[1], defaultVal: 0)
                let rw = parseCGFloat(rect[2], defaultVal: 0)
                let rh = parseCGFloat(rect[3], defaultVal: 0)
                x = rx + rw / 2.0
                y = ry + rh / 2.0
            } else if let rect = json["SubAreaRectNorm"] as? [Any], rect.count == 4 {
                let rx = parseCGFloat(rect[0], defaultVal: 0)
                let ry = parseCGFloat(rect[1], defaultVal: 0)
                let rw = parseCGFloat(rect[2], defaultVal: 0)
                let rh = parseCGFloat(rect[3], defaultVal: 0)
                x = rx + rw / 2.0
                y = ry + rh / 2.0
            } else if let targetArr = json["target"] as? [Any], targetArr.count >= 2 {
                x = parseCGFloat(targetArr[0], defaultVal: .nan)
                y = parseCGFloat(targetArr[1], defaultVal: .nan)
            }
        }

        if x > 1.5 || y > 1.5 {
            x /= 1000.0
            y /= 1000.0
        }

        var zoom = parseCGFloat(json["suggested_zoom"], defaultVal: parseCGFloat(json["recommended_zoom"], defaultVal: parseCGFloat(json["zoom"], defaultVal: .nan)))
        if !zoom.isFinite, let focalMm = json["ExifFocalLength"] {
            let mm = parseCGFloat(focalMm, defaultVal: .nan)
            if mm.isFinite && mm > 0 {
                zoom = mm / 24.0
            }
        }
        if !zoom.isFinite && x.isFinite && y.isFinite && (0...1).contains(x) && (0...1).contains(y) {
            zoom = 1.0
        }

        return x.isFinite && y.isFinite && zoom.isFinite &&
            (0...1).contains(x) && (0...1).contains(y) && (0.5...8.0).contains(zoom)
    }

    // MARK: - Self-Healing JSON Cleaner & Fallback Extractor

    private static let thinkTagRegex = try? NSRegularExpression(pattern: "(?s)<think>.*?</think>", options: [])
    private static let thoughtTagRegex = try? NSRegularExpression(pattern: "(?s)<thought>.*?</thought>", options: [])
    private static let jsonFenceRegex = try? NSRegularExpression(pattern: "(?s)```(?:json)?\\s*(\\{.*?\\})\\s*```", options: [])
    private static let trailingCommaRegex = try? NSRegularExpression(pattern: ",\\s*([}\\]])", options: [])

    public static func cleanAndParseJSON(from rawText: String) -> [String: Any]? {
        var text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Strip reasoning/thinking tags (DeepSeek R1 / Qwen thinking / Kimi / Ollama)
        if let thinkRegex = thinkTagRegex {
            let range = NSRange(location: 0, length: text.utf16.count)
            text = thinkRegex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
        }
        if let thoughtRegex = thoughtTagRegex {
            let range = NSRange(location: 0, length: text.utf16.count)
            text = thoughtRegex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // 2. Search for ```json ... ``` or ``` ... ``` markdown code block first
        if let fenceRegex = jsonFenceRegex {
            let range = NSRange(location: 0, length: text.utf16.count)
            if let match = fenceRegex.firstMatch(in: text, options: [], range: range),
               let r = Range(match.range(at: 1), in: text) {
                let candidate = String(text[r])
                if let data = candidate.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    return obj
                }
            }
        }

        // 3. Strip markdown code fences if present
        if text.hasPrefix("```json") {
            text = String(text.dropFirst(7))
        } else if text.hasPrefix("```") {
            text = String(text.dropFirst(3))
        }
        if text.hasSuffix("```") {
            text = String(text.dropLast(3))
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // 4. Locate outermost braces
        if let firstBrace = text.firstIndex(of: "{") {
            if let lastBrace = text.lastIndex(of: "}"), lastBrace >= firstBrace {
                text = String(text[firstBrace...lastBrace])
            } else {
                text = String(text[firstBrace...])
            }
        }

        // 5. Direct parse
        if let data = text.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return obj
        }

        // 6. Trailing comma sanitation: e.g. `, }` or `, ]`
        var sanitized = text
        if let regex = trailingCommaRegex {
            let range = NSRange(location: 0, length: sanitized.utf16.count)
            sanitized = regex.stringByReplacingMatches(in: sanitized, options: [], range: range, withTemplate: "$1")
            if let data = sanitized.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return obj
            }
        }

        // 7. Self-repair unclosed quotes and brackets if truncated by token limits
        var openBraces = 0
        var openBrackets = 0
        var inQuotes = false
        var isEscaped = false

        for char in sanitized {
            if isEscaped {
                isEscaped = false
                continue
            }
            if char == "\\" {
                isEscaped = true
                continue
            }
            if char == "\"" {
                inQuotes.toggle()
                continue
            }
            if !inQuotes {
                if char == "{" { openBraces += 1 }
                else if char == "}" { openBraces = max(0, openBraces - 1) }
                else if char == "[" { openBrackets += 1 }
                else if char == "]" { openBrackets = max(0, openBrackets - 1) }
            }
        }

        if inQuotes {
            sanitized.append("\"")
        }
        while openBrackets > 0 {
            sanitized.append("]")
            openBrackets -= 1
        }
        while openBraces > 0 {
            sanitized.append("}")
            openBraces -= 1
        }

        if let data = sanitized.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return obj
        }

        // 8. Fallback to regex token extraction if JSON syntax is damaged
        if let fallback = regexExtractFallbackFraming(from: text, modelUsed: "self-repair", latencyMs: 0) {
            var dict: [String: Any] = [
                "subject_x": fallback.subjectX,
                "subject_y": fallback.subjectY,
                "composition_x": fallback.compositionAnchorX,
                "composition_y": fallback.compositionAnchorY,
                "target_x": fallback.targetX,
                "target_y": fallback.targetY,
                "suggested_zoom": fallback.suggestedZoom,
                "composition_rule": fallback.compositionRule.rawValue,
                "scene_type": fallback.sceneType.rawValue,
                "explanation": fallback.explanation,
                "recommended_preset": fallback.recommendedPreset.displayName,
                "preset_explanation": fallback.presetExplanation
            ]
            if let ev = fallback.recommendedEVBias {
                dict["recommended_ev_bias"] = ev
            }
            return dict
        }

        return nil
    }

    public static func regexExtractFallbackFraming(from text: String, modelUsed: String, latencyMs: Int) -> GeminiFramingResponse? {
        func extractNumber(forKey key: String) -> Double? {
            let pattern = "\"\(key)\"\\s*:\\s*(-?[0-9.]+)"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let match = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: text.utf16.count)),
                  let r = Range(match.range(at: 1), in: text) else { return nil }
            return Double(text[r])
        }

        func extractString(forKey key: String) -> String? {
            let pattern = "\"\(key)\"\\s*:\\s*\"([^\"]*)\""
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let match = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: text.utf16.count)),
                  let r = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[r])
        }

        guard let rawX = extractNumber(forKey: "target_x") ?? extractNumber(forKey: "subject_x"),
              let rawY = extractNumber(forKey: "target_y") ?? extractNumber(forKey: "subject_y"),
              let rawZoom = extractNumber(forKey: "suggested_zoom"),
              rawX.isFinite, rawY.isFinite, rawZoom.isFinite,
              (0...1).contains(rawX), (0...1).contains(rawY),
              (0.5...8.0).contains(rawZoom) else { return nil }
        let targetX = CGFloat(rawX)
        let targetY = CGFloat(rawY)
        let zoom = CGFloat(rawZoom)
        let explanation = extractString(forKey: "explanation") ?? "Đã căn chỉnh tiêu điểm và bố cục ảnh"
        let sceneTypeStr = extractString(forKey: "scene_type") ?? "general"
        let compRuleStr = extractString(forKey: "composition_rule") ?? "golden_ratio"
        let colorGradeStr = extractString(forKey: "color_grade") ?? "softwarm"
        let tempK = Float(extractNumber(forKey: "temperature_k") ?? 5500)
        let sat = Float(extractNumber(forKey: "saturation") ?? 1.05)
        let con = Float(extractNumber(forKey: "contrast") ?? 1.04)
        let shadow = Float(extractNumber(forKey: "shadow_lift") ?? 0.04)
        let hl = Float(extractNumber(forKey: "highlight_roll") ?? 0.95)
        let exp = Float(extractNumber(forKey: "exposure_bias") ?? 0.0)
        let warmth = Float(extractNumber(forKey: "warmth_shift") ?? 0.0)
        let tint = Float(extractNumber(forKey: "tint_shift") ?? 0.0)
        let diag = extractString(forKey: "diagnosis") ?? "Cân bằng màu sắc tự nhiên"

        let colorRecipe = GeminiColorRecipe(
            temperatureK: tempK,
            saturation: sat,
            contrast: con,
            shadowLift: shadow,
            highlightRoll: hl,
            grain: 0.0,
            vignette: 0.02,
            warmthShift: warmth,
            tintShift: tint,
            exposureBias: exp,
            colorGrade: parseColorGrade(colorGradeStr),
            diagnosis: diag
        )

        let presetRaw = extractString(forKey: "recommended_film_preset") ?? extractString(forKey: "recommended_preset") ?? ""
        let sceneType = parseSceneType(sceneTypeStr)
        let recPreset = FilmPreset.match(from: presetRaw) ?? sceneType.recommendedFilter
        let presetExpl = extractString(forKey: "preset_explanation") ?? "\(recPreset.displayName) — Tối ưu cho bối cảnh \(sceneType.localizedName)"

        let rawSubjX = extractNumber(forKey: "subject_x")
        let rawSubjY = extractNumber(forKey: "subject_y")
        let subjX = CGFloat(rawSubjX ?? Double(targetX))
        let subjY = CGFloat(rawSubjY ?? Double(targetY))
        let compX = CGFloat(extractNumber(forKey: "composition_x") ?? extractNumber(forKey: "composition_anchor_x") ?? 0.5)
        let compY = CGFloat(extractNumber(forKey: "composition_y") ?? extractNumber(forKey: "composition_anchor_y") ?? 0.5)
        let shotScale = extractString(forKey: "shot_scale") ?? "medium_portrait"
        var estSize: CGSize? = nil
        if let sw = extractNumber(forKey: "subject_w"), let sh = extractNumber(forKey: "subject_h"), sw > 0, sh > 0 {
            estSize = CGSize(width: CGFloat(sw), height: CGFloat(sh))
        }

        return GeminiFramingResponse(
            targetX: max(0.02, min(0.98, targetX)),
            targetY: max(0.02, min(0.98, targetY)),
            suggestedZoom: max(0.5, min(8.0, zoom)),
            sceneType: sceneType,
            colorRecipe: colorRecipe,
            compositionRule: parseCompositionRule(compRuleStr),
            explanation: explanation,
            modelUsed: modelUsed,
            latencyMs: latencyMs,
            recommendedPreset: recPreset,
            presetExplanation: presetExpl,
            recommendedEVBias: Float(exp),
            lightingScene: nil,
            subjectX: subjX,
            subjectY: subjY,
            compositionAnchorX: compX,
            compositionAnchorY: compY,
            estimatedSubjectSize: estSize,
            shotScale: shotScale
        )
    }

    // MARK: - Unshackled Creative Director-of-Photography Prompt (Native 0..1000 Spatial Grounding)

    private func buildPrompt(
        colorMetrics: ImageColorMetrics? = nil,
        preferredRule: CompositionRule = .dynamicAI,
        includeColorGrading: Bool = false
    ) -> String {
        let ruleGuidance: String = {
            if preferredRule == .dynamicAI {
                return """
                - Choose the composition that genuinely elevates THIS exact frame—do not default mechanically to rule_of_thirds or golden_ratio.
                - Read the scene freely: eye/gaze direction (looking_room), architectural or mirrored balance (center_symmetry), converging roads/corridors/lines (leading_lines), natural doorways/arches/windows (frame_in_frame), calm empty expanse (negative_space), dynamic tilted motion or geometry (diagonal), curved organic flow (golden_spiral), harmonious off-center balance (golden_ratio), or classic horizon balance (rule_of_thirds).
                """
            }
            return """
            - The photographer explicitly selected `\(preferredRule.rawValue)` (\(preferredRule.displayNameVietnamese)). Compose creatively to fulfill this rule without clipping a face or main subject, and output `\(preferredRule.rawValue)` in `composition_rule`.
            """
        }()

        let corePrompt = """
        You are a master photographer and cinematographer looking directly at a clean camera viewfinder frame. Use your full visual intelligence—no pre-baked hints or rigid templates.

        Coordinate system: integers in 0..1000 with [0, 0] at top-left and [1000, 1000] at bottom-right.

        1. SEE THE STORY (`hero_box_2d`, `focal_point`):
           - Find the true hero subject or visual centerpiece of the frame (person, face, pet, product, food, architecture, vanishing point, light pocket, or landscape anchor).
           - `hero_box_2d`: tight `[ymin, xmin, ymax, xmax]` around the primary subject in 0..1000.
           - `focal_point`: exact `[y, x]` anchor inside `hero_box_2d` (dominant eye/upper face for people/animals; strongest structural focal point for objects/architecture/scenes).

        2. COMPOSE FREELY (`frame_anchor`, `composition_rule`):
        \(ruleGuidance)
           - `frame_anchor`: `[y, x]` in 80..920 specifying where `focal_point` should land in the FINAL framed photograph. Place it freely wherever balance, gaze lead room, headroom, and visual tension feel strongest. The camera computes the optical aim vector automatically from `focal_point`, `frame_anchor`, and `suggested_zoom`.

        3. DECIDE FOCAL LENGTH / ZOOM (`suggested_zoom`, range `1.0` to `5.0`):
           - Choose any continuous zoom multiplier from `1.0` to `5.0`:
             * Small, distant, or edge-cluttered subject -> zoom decisively (`2.0` to `5.0`) to isolate the subject cleanly without cropping heads/faces.
             * Medium subject needing tighter compression -> `1.2` to `2.2`.
             * Grand architecture, vast landscape, intimate wide story, or already well-filled subject -> keep `1.0`.

        4. OUTPUT:
           - Return ONLY valid JSON matching the schema. Keep `explanation` ultra-concise in Vietnamese (strictly 10-16 words max describing what you saw, why that framing works, and why that zoom was chosen).
        """

        guard includeColorGrading else {
            return corePrompt
        }

        let lightNote = colorMetrics.map {
            String(format: "Light meter: luma=%.2f, warmth=%.2f, tint=%.2f, contrast=%.2f (%@).", $0.averageLuma, $0.warmthCast, $0.tintCast, $0.contrastScore, $0.lightingSummary)
        } ?? ""

        let presetsCatalog = """
        5. MASTER EDITORIAL COLOR & FILM PRESET (\(lightNote)):
           Act as a senior Leica / Capture One colorist. Select `recommended_preset`, `recommended_ev_bias` (-1.2..1.2), `lighting_scene`, `preset_explanation` (concise Vietnamese), and physically calibrated `color_recipe` deltas (ALL numbers strictly in schema delta ranges where 0.0 = neutral, NEVER -100..100):
           - WHITE BALANCE: If indoor tungsten/yellow cast is unnatural (warmth meter > 0.14 outside sunset/candlelight), actively neutralize with negative `warmth` (-0.12..-0.35); if cool blue shade (warmth < -0.10), warm gently (+0.08..+0.25). Counter green fluorescent cast with positive `tint` (+0.06..+0.20).
           - DYNAMIC RANGE: Pull `highlights` negative (-0.18..-0.65) to protect bright skies, glass reflections, and skin speculars. Lift `shadows` (+0.12..+0.55) on backlit/underexposed subjects while keeping deep blacks rich via balanced `contrast` (+0.05..+0.30).
           - NATURAL COLOR: Prefer `vibrance` (+0.08..+0.32) over heavy `saturation`; protect human skin tones (keep `saturation` <= 0.16 on portraits). Avoid artificial HDR look.
           - Preset catalog:
           - Fuji: Classic Chrome, Fuji Pro 400H, Fuji Velvia 50, Classic Neg, Astia 100F, Neopan Acros
           - Kodak: Kodak Portra 400, Kodak Gold 200, Kodak ColorPlus, Kodak Ektar 100, Kodak Tri-X 400, Kodak 500D
           - CCD/Vintage: CCD1, D-CCD, BlueSK, MangaCam, G-CCD, InstaLite, 1998, LOMO LC-A, 120LG, FXN 35, Toy K, CineStill 800T, 1998 Street, Cyanotype
           - Ricoh/Canon/Instant/Clean: GR3 Positive, GR Negative, GR High-B&W, GR F, GR Street, PowerShot G, Canon IXUS, Canon EOS 5D, POLA 600, SX-70, MINI 7, Original Clean, Studio Natural, Teal & Orange, Sunset Glow, Tokyo Clean, HK Cinema 90s, Leica Monochrom, Noir High Contrast, FUJI X, CPM35, Bleach Bypass
        """

        return corePrompt + "\n\n" + presetsCatalog
    }

    // MARK: - 100% Cloud-AI-Driven Framing & Zoom Geometry (Trusts Gemini's Own Box First)
    public static func computeOptimalFramingGeometry(
        rawSubjectPoint: CGPoint,
        rawCompositionPoint: CGPoint?,
        rawTargetPoint: CGPoint,
        rawZoom: CGFloat,
        shotScale: String,
        compositionRule: CompositionRule,
        sensorSubjectRect: CGRect?,
        sensorFaceRects: [CGRect],
        aiEstimatedSize: CGSize?,
        aiSubjectBox: CGRect? = nil
    ) -> (subjectAnchor: CGPoint, compositionAnchor: CGPoint, cameraAimPoint: CGPoint, optimalZoom: CGFloat) {
        // 1. Giữ nguyên 100% tọa độ chủ thể do Cloud AI quyết định
        let sPoint = CGPoint(
            x: max(0.02, min(0.98, rawSubjectPoint.x.isFinite ? rawSubjectPoint.x : 0.5)),
            y: max(0.02, min(0.98, rawSubjectPoint.y.isFinite ? rawSubjectPoint.y : 0.5))
        )

        // 2. Giữ nguyên 100% điểm bố cục đích G do Cloud AI quyết định
        let gPoint: CGPoint
        if let comp = rawCompositionPoint,
           comp.x.isFinite, comp.y.isFinite,
           (0.05...0.95).contains(comp.x), (0.05...0.95).contains(comp.y) {
            gPoint = comp
        } else {
            gPoint = sPoint
        }

        // 3. Mức zoom liên tục 1.0x - 5.0x do Cloud AI quyết định
        var finalZoom: CGFloat
        if rawZoom.isFinite && rawZoom >= 1.0 {
            finalZoom = max(1.0, min(5.0, (rawZoom * 100.0).rounded() / 100.0))
        } else {
            finalZoom = 1.0
        }

        // 4. Giải bài toán chiếu quang học chính xác C_aim = S - (G - 0.5) / Z
        var effZ = max(1.0, finalZoom)
        let opticalAimX = sPoint.x - (gPoint.x - 0.5) / effZ
        let opticalAimY = sPoint.y - (gPoint.y - 0.5) / effZ

        var rawAimX: CGFloat = opticalAimX
        var rawAimY: CGFloat = opticalAimY
        if rawTargetPoint.x.isFinite && rawTargetPoint.y.isFinite {
            if hypot(rawTargetPoint.x - opticalAimX, rawTargetPoint.y - opticalAimY) <= 0.05 {
                rawAimX = rawTargetPoint.x
                rawAimY = rawTargetPoint.y
            }
        }

        // 5. Bảo vệ Headroom & Biên Chủ thể ưu tiên theo chính hero_box_2d do Cloud AI nhìn thấy
        // (không để hộp Vision cục bộ yếu/lệch bóp nghẹt mức zoom của Cloud AI!)
        let scaleLower = shotScale.lowercased()
        let isTightMacroOrCloseUp = scaleLower.contains("macro") || scaleLower.contains("close")
        if !isTightMacroOrCloseUp && effZ > 1.05 {
            let protectRect: CGRect? = {
                if let aiBox = aiSubjectBox,
                   aiBox.width > 0.02, aiBox.height > 0.02,
                   aiBox.minX.isFinite, aiBox.minY.isFinite, aiBox.maxX.isFinite, aiBox.maxY.isFinite,
                   aiBox.width * aiBox.height < 0.78 {
                    let isPortraitBox = aiBox.height > aiBox.width * 1.15 && aiBox.height > 0.35
                    return CGRect(
                        x: aiBox.minX,
                        y: aiBox.minY,
                        width: aiBox.width,
                        height: isPortraitBox ? aiBox.height * 0.58 : aiBox.height
                    )
                }
                let validFaces = sensorFaceRects.filter {
                    $0.width > 0.01 && $0.height > 0.01 &&
                    $0.minX.isFinite && $0.minY.isFinite && $0.maxX.isFinite && $0.maxY.isFinite
                }
                if !validFaces.isEmpty {
                    return validFaces.dropFirst().reduce(validFaces[0]) { $0.union($1) }
                }
                if let sub = sensorSubjectRect, sub.width > 0.02, sub.height > 0.02,
                   sub.width * sub.height < 0.72 {
                    return CGRect(x: sub.minX, y: sub.minY, width: sub.width, height: min(sub.height, sub.height * 0.65))
                }
                return nil
            }()
            if let rect = protectRect {
                let margin: CGFloat = 0.035
                let spanX = max(abs(rect.minX - rawAimX), abs(rect.maxX - rawAimX))
                let spanY = max(abs(rect.minY - rawAimY), abs(rect.maxY - rawAimY))
                let maxSpan = max(spanX, spanY)
                if maxSpan > 0.01 {
                    let maxSafeZoom = (0.5 - margin) / maxSpan
                    if maxSafeZoom < effZ {
                        finalZoom = max(1.0, (maxSafeZoom * 100.0).rounded() / 100.0)
                        effZ = finalZoom
                        rawAimX = sPoint.x - (gPoint.x - 0.5) / effZ
                        rawAimY = sPoint.y - (gPoint.y - 0.5) / effZ
                    }
                }
                let projTopY = 0.5 + (rect.minY - rawAimY) * effZ
                if projTopY < margin {
                    rawAimY = rect.minY - (margin - 0.5) / effZ
                }
            } else if let size = aiEstimatedSize, size.height > 0.04 {
                let estimatedTopY = max(0.01, sPoint.y - size.height * 0.38)
                let projectedTopInCrop = 0.5 + (estimatedTopY - rawAimY) * effZ
                if projectedTopInCrop < 0.04 {
                    rawAimY = estimatedTopY - (0.04 - 0.5) / effZ
                }
            }
        }

        let aimPoint = CGPoint(
            x: max(0.05, min(0.95, rawAimX)),
            y: max(0.05, min(0.95, rawAimY))
        )

        return (
            subjectAnchor: sPoint,
            compositionAnchor: gPoint,
            cameraAimPoint: aimPoint,
            optimalZoom: finalZoom
        )
    }

    public static func computeOptimalFramingGeometry(
        subjectPoint: CGPoint,
        compositionAnchor: CGPoint,
        currentZoom: CGFloat,
        suggestedZoom: CGFloat,
        shotScale: String,
        subjectSize: CGSize
    ) -> (cameraAimPoint: CGPoint, optimalZoom: CGFloat) {
        let res = computeOptimalFramingGeometry(
            rawSubjectPoint: subjectPoint,
            rawCompositionPoint: compositionAnchor,
            rawTargetPoint: subjectPoint,
            rawZoom: suggestedZoom,
            shotScale: shotScale,
            compositionRule: .goldenRatio,
            sensorSubjectRect: nil,
            sensorFaceRects: [],
            aiEstimatedSize: subjectSize
        )
        return (cameraAimPoint: res.cameraAimPoint, optimalZoom: res.optimalZoom)
    }

    // MARK: - Response Parsing

    public static func parseGeminiResponse(_ json: [String: Any], modelUsed: String, latencyMs: Int) -> GeminiFramingResponse {
        var boxCenterX: CGFloat = .nan
        var boxCenterY: CGFloat = .nan
        var boxWidth: CGFloat = .nan
        var boxHeight: CGFloat = .nan
        var boxMinX: CGFloat = .nan
        var boxMaxX: CGFloat = .nan
        var boxMinY: CGFloat = .nan
        var boxMaxY: CGFloat = .nan

        var parsedSubjectBox: CGRect? = nil
        if let box = (json["hero_box_2d"] as? [Any]) ?? (json["subject_box_2d"] as? [Any]), box.count == 4 {
            let rawVals = box.map { parseCGFloat($0, defaultVal: .nan) }
            if rawVals.allSatisfy({ $0.isFinite }) {
                let scale: CGFloat = (rawVals.max() ?? 0) > 1.5 ? 1000.0 : 1.0
                let ymin = max(0.0, min(1.0, rawVals[0] / scale))
                let xmin = max(0.0, min(1.0, rawVals[1] / scale))
                let ymax = max(ymin, min(1.0, rawVals[2] / scale))
                let xmax = max(xmin, min(1.0, rawVals[3] / scale))
                boxMinX = xmin
                boxMaxX = xmax
                boxMinY = ymin
                boxMaxY = ymax
                boxWidth = max(0.04, xmax - xmin)
                boxHeight = max(0.04, ymax - ymin)
                boxCenterX = xmin + boxWidth * 0.5
                boxCenterY = ymin + boxHeight * 0.38
                parsedSubjectBox = CGRect(x: xmin, y: ymin, width: boxWidth, height: boxHeight)
            }
        }

        var focalFromPairX: CGFloat = .nan
        var focalFromPairY: CGFloat = .nan
        if let fp = json["focal_point"] as? [Any], fp.count >= 2 {
            let fy = parseCGFloat(fp[0], defaultVal: .nan)
            let fx = parseCGFloat(fp[1], defaultVal: .nan)
            if fx.isFinite && fy.isFinite {
                let scale: CGFloat = max(fx, fy) > 1.5 ? 1000.0 : 1.0
                focalFromPairX = max(0.0, min(1.0, fx / scale))
                focalFromPairY = max(0.0, min(1.0, fy / scale))
            }
        }

        var anchorFromPairX: CGFloat = .nan
        var anchorFromPairY: CGFloat = .nan
        if let fa = json["frame_anchor"] as? [Any], fa.count >= 2 {
            let ay = parseCGFloat(fa[0], defaultVal: .nan)
            let ax = parseCGFloat(fa[1], defaultVal: .nan)
            if ax.isFinite && ay.isFinite {
                let scale: CGFloat = max(ax, ay) > 1.5 ? 1000.0 : 1.0
                anchorFromPairX = max(0.05, min(0.95, ax / scale))
                anchorFromPairY = max(0.05, min(0.95, ay / scale))
            }
        }

        var rawTargetX = parseCGFloat(json["target_x"], defaultVal: .nan)
        var rawTargetY = parseCGFloat(json["target_y"], defaultVal: .nan)
        if rawTargetX.isFinite && rawTargetY.isFinite && (rawTargetX > 1.5 || rawTargetY > 1.5) {
            rawTargetX /= 1000.0
            rawTargetY /= 1000.0
        }

        if !rawTargetX.isFinite || !rawTargetY.isFinite {
            if focalFromPairX.isFinite && focalFromPairY.isFinite {
                rawTargetX = focalFromPairX
                rawTargetY = focalFromPairY
            } else if boxCenterX.isFinite && boxCenterY.isFinite {
                rawTargetX = boxCenterX
                rawTargetY = boxCenterY
            } else if let rect = json["sub_area_rect_norm"] as? [Any], rect.count == 4 {
                let rx = parseCGFloat(rect[0], defaultVal: 0)
                let ry = parseCGFloat(rect[1], defaultVal: 0)
                let rw = parseCGFloat(rect[2], defaultVal: 0)
                let rh = parseCGFloat(rect[3], defaultVal: 0)
                rawTargetX = rx + rw / 2.0
                rawTargetY = ry + rh / 2.0
            } else if let rect = json["SubAreaRectNorm"] as? [Any], rect.count == 4 {
                let rx = parseCGFloat(rect[0], defaultVal: 0)
                let ry = parseCGFloat(rect[1], defaultVal: 0)
                let rw = parseCGFloat(rect[2], defaultVal: 0)
                let rh = parseCGFloat(rect[3], defaultVal: 0)
                rawTargetX = rx + rw / 2.0
                rawTargetY = ry + rh / 2.0
            } else if let targetArr = json["target"] as? [Any], targetArr.count >= 2 {
                rawTargetX = parseCGFloat(targetArr[0], defaultVal: 0.5)
                rawTargetY = parseCGFloat(targetArr[1], defaultVal: 0.5)
            } else {
                rawTargetX = parseCGFloat(json["subject_x"], defaultVal: 0.5)
                rawTargetY = parseCGFloat(json["subject_y"], defaultVal: 0.5)
            }
        }
        var subjectX = focalFromPairX.isFinite ? focalFromPairX : parseCGFloat(json["subject_x"], defaultVal: boxCenterX.isFinite ? boxCenterX : rawTargetX)
        var subjectY = focalFromPairY.isFinite ? focalFromPairY : parseCGFloat(json["subject_y"], defaultVal: boxCenterY.isFinite ? boxCenterY : rawTargetY)
        if subjectX > 1.5 || subjectY > 1.5 {
            subjectX /= 1000.0
            subjectY /= 1000.0
        }
        // Nếu có hero_box_2d / subject_box_2d hợp lệ mà focal_point lệch hẳn ra ngoài khung chủ thể, neo lại vào trong box
        if boxCenterX.isFinite && boxCenterY.isFinite && boxMinX.isFinite && boxMaxX.isFinite && boxMinY.isFinite && boxMaxY.isFinite {
            let marginX = max(0.01, boxWidth * 0.08)
            let marginY = max(0.01, boxHeight * 0.08)
            if subjectX < boxMinX - marginX || subjectX > boxMaxX + marginX {
                subjectX = boxCenterX
            }
            if subjectY < boxMinY - marginY || subjectY > boxMaxY + marginY {
                subjectY = boxCenterY
            }
        }
        var compX = anchorFromPairX.isFinite ? anchorFromPairX : parseCGFloat(json["composition_x"], defaultVal: parseCGFloat(json["composition_anchor_x"], defaultVal: subjectX))
        var compY = anchorFromPairY.isFinite ? anchorFromPairY : parseCGFloat(json["composition_y"], defaultVal: parseCGFloat(json["composition_anchor_y"], defaultVal: subjectY))
        if compX > 1.5 || compY > 1.5 {
            compX /= 1000.0
            compY /= 1000.0
        }
        let shotScale = (json["shot_scale"] as? String) ?? "medium_portrait"

        var estSize: CGSize? = nil
        var sw = parseCGFloat(json["subject_w"], defaultVal: boxWidth)
        var sh = parseCGFloat(json["subject_h"], defaultVal: boxHeight)
        if sw > 1.5 || sh > 1.5 {
            sw /= 1000.0
            sh /= 1000.0
        }
        if sw.isFinite, sh.isFinite, sw > 0, sh > 0 {
            estSize = CGSize(width: max(0.04, min(0.98, sw)), height: max(0.04, min(0.98, sh)))
        }

        var suggestedZoom = parseCGFloat(json["suggested_zoom"], defaultVal: parseCGFloat(json["recommended_zoom"], defaultVal: parseCGFloat(json["zoom"], defaultVal: 1.0)))
        if let focalMm = json["ExifFocalLength"] {
            let mm = parseCGFloat(focalMm, defaultVal: .nan)
            if mm.isFinite && mm > 0 {
                suggestedZoom = mm / 24.0
            }
        }
        let explanation = (json["explanation"] as? String) ?? "AI phân tích bố cục hoàn tất"

        let sceneType = parseSceneType((json["scene_type"] as? String) ?? "general")
        let compositionRule = parseCompositionRule((json["composition_rule"] as? String) ?? "golden_ratio")

        var colorRecipe = GeminiColorRecipe.defaultRecipe
        if let colorJson = json["color_recipe"] as? [String: Any] {
            let gradeStr = (colorJson["color_grade"] as? String) ?? "softwarm"
            let grade = parseColorGrade(gradeStr)

            // Unit-safe delta normalizer: converts accidental [-100..100] responses cleanly into [-1..1] deltas.
            func normDelta(_ raw: Any?, _ lo: Float, _ hi: Float, _ def: Float) -> Float {
                var v = parseFloat(raw, defaultVal: def)
                if abs(v) > 2.2 { v /= 100.0 }
                return max(lo, min(hi, v))
            }

            let warmthDelta: Float = {
                if let ws = colorJson["warmth_shift"] {
                    return normDelta(ws, -0.45, 0.45, 0.0)
                }
                if let w = colorJson["warmth"] {
                    let rawW = parseFloat(w, defaultVal: 0.0)
                    // If model returned Kelvin (2500..9000), convert back to signed warmth shift
                    if rawW > 1500.0 {
                        return max(-0.45, min(0.45, (rawW - 5500.0) / 2200.0))
                    }
                    return normDelta(w, -0.45, 0.45, 0.0)
                }
                return 0.0
            }()

            let tempK: Float = {
                if let tk = colorJson["temperature_k"] {
                    let rawK = parseFloat(tk, defaultVal: 5500.0)
                    if rawK >= 2200.0 && rawK <= 10000.0 { return rawK }
                }
                return max(3600.0, min(7800.0, 5500.0 + warmthDelta * 2200.0))
            }()

            // Support BOTH calibrated signed delta [-0.5..+0.5] AND legacy multiplier [0.7..1.4] cleanly
            let satMult: Float = {
                let raw = parseFloat(colorJson["saturation"], defaultVal: 0.0)
                if raw >= 0.65 && raw <= 1.45 { return raw }
                let d = abs(raw) > 2.2 ? (raw / 100.0) : raw
                let vib = normDelta(colorJson["vibrance"], -0.25, 0.45, 0.0)
                return max(0.72, min(1.38, 1.0 + d * 0.55 + vib * 0.25))
            }()

            let contrastMult: Float = {
                let raw = parseFloat(colorJson["contrast"], defaultVal: 0.0)
                if raw >= 0.78 && raw <= 1.38 { return raw }
                let d = abs(raw) > 2.2 ? (raw / 100.0) : raw
                return max(0.84, min(1.32, 1.0 + d * 0.48))
            }()

            let shadowLiftVal: Float = {
                if let sl = colorJson["shadow_lift"] {
                    return max(0.0, min(0.25, parseFloat(sl, defaultVal: 0.02)))
                }
                let shDelta = normDelta(colorJson["shadows"], -0.35, 0.75, 0.0)
                return max(0.0, min(0.25, max(0.0, shDelta) * 0.30))
            }()

            let highlightRollVal: Float = {
                if let hr = colorJson["highlight_roll"] {
                    return max(0.70, min(1.00, parseFloat(hr, defaultVal: 0.95)))
                }
                let hlDelta = normDelta(colorJson["highlights"], -0.85, 0.40, 0.0)
                // Negative highlights delta pulls down bright highlights -> lower highlightRoll (0.72..1.00)
                return max(0.72, min(1.00, 1.0 + min(0.0, hlDelta) * 0.30))
            }()

            colorRecipe = GeminiColorRecipe(
                temperatureK: tempK,
                saturation: satMult,
                contrast: contrastMult,
                shadowLift: shadowLiftVal,
                highlightRoll: highlightRollVal,
                grain: clampF(colorJson["grain"], 0.00, 0.05, 0.00),
                vignette: normDelta(colorJson["vignette"], 0.00, 0.35, 0.00),
                warmthShift: warmthDelta,
                tintShift: normDelta(colorJson["tint_shift"] ?? colorJson["tint"], -0.30, 0.30, 0.0),
                exposureBias: normDelta(colorJson["exposure_bias"] ?? colorJson["exposure_ev"], -1.2, 1.2, 0.0),
                colorGrade: grade,
                diagnosis: (colorJson["diagnosis"] as? String) ?? "Đã cân chỉnh màu sắc thích ứng bối cảnh"
            )
        }

        let presetRaw = (json["recommended_film_preset"] as? String) ?? (json["recommended_preset"] as? String) ?? ""
        let recPreset = FilmPreset.match(from: presetRaw) ?? sceneType.recommendedFilter
        let presetExpl = (json["preset_explanation"] as? String) ?? "\(recPreset.displayName) — Tối ưu cho bối cảnh \(sceneType.localizedName)"

        let evRaw = (json["recommended_ev_bias"] as? NSNumber)?.floatValue ?? (json["ev_bias"] as? NSNumber)?.floatValue ?? (json["exposure_bias"] as? NSNumber)?.floatValue
        let lightingScene = (json["lighting_scene"] as? String) ?? (json["lighting"] as? String)

        let effZ = max(0.5, min(8.0, suggestedZoom))
        let derivedAimX = subjectX - (compX - 0.5) / effZ
        let derivedAimY = subjectY - (compY - 0.5) / effZ
        let finalTargetX = (rawTargetX.isFinite && abs(rawTargetX - derivedAimX) <= 0.05) ? rawTargetX : derivedAimX
        let finalTargetY = (rawTargetY.isFinite && abs(rawTargetY - derivedAimY) <= 0.05) ? rawTargetY : derivedAimY

        return GeminiFramingResponse(
            targetX: max(0.05, min(0.95, finalTargetX)),
            targetY: max(0.05, min(0.95, finalTargetY)),
            suggestedZoom: effZ,
            sceneType: sceneType,
            colorRecipe: colorRecipe,
            compositionRule: compositionRule,
            explanation: explanation,
            modelUsed: modelUsed,
            latencyMs: latencyMs,
            recommendedPreset: recPreset,
            presetExplanation: presetExpl,
            recommendedEVBias: evRaw ?? colorRecipe.exposureBias,
            lightingScene: lightingScene,
            subjectX: max(0.02, min(0.98, subjectX)),
            subjectY: max(0.02, min(0.98, subjectY)),
            compositionAnchorX: max(0.02, min(0.98, compX)),
            compositionAnchorY: max(0.02, min(0.98, compY)),
            estimatedSubjectSize: estSize,
            subjectBox: parsedSubjectBox,
            shotScale: shotScale
        )
    }

    // MARK: - Parse Helpers

    private static func parseFloat(_ val: Any?, defaultVal: Float) -> Float {
        let parsed: Float?
        if let num = val as? NSNumber {
            parsed = num.floatValue
        } else if let d = val as? Double {
            parsed = Float(d)
        } else if let f = val as? Float {
            parsed = f
        } else if let s = val as? String {
            parsed = Float(s)
        } else {
            parsed = nil
        }
        guard let parsed = parsed, parsed.isFinite else { return defaultVal }
        return parsed
    }

    private static func parseCGFloat(_ val: Any?, defaultVal: CGFloat) -> CGFloat {
        let parsed: Double?
        if let num = val as? NSNumber {
            parsed = num.doubleValue
        } else if let d = val as? Double {
            parsed = d
        } else if let f = val as? Float {
            parsed = Double(f)
        } else if let s = val as? String {
            var clean = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.lowercased().hasSuffix("x") {
                clean = String(clean.dropLast()).trimmingCharacters(in: .whitespaces)
            } else if clean.lowercased().hasSuffix("mm") {
                if let mm = Double(clean.dropLast(2).trimmingCharacters(in: .whitespaces)) {
                    clean = String(mm / 26.0)
                }
            }
            parsed = Double(clean)
        } else {
            parsed = nil
        }
        guard let parsed = parsed, parsed.isFinite else { return defaultVal }
        return CGFloat(parsed)
    }

    private static func clampF(_ val: Any?, _ minV: Float, _ maxV: Float, _ defV: Float) -> Float {
        let v = parseFloat(val, defaultVal: defV)
        return max(minV, min(maxV, v))
    }

    private static func parseSceneType(_ s: String) -> DetectedSceneType {
        switch s.lowercased() {
        case "portrait", "person", "human", "face": return .portrait
        case "pet", "animal", "dog", "cat": return .pet
        case "landscape", "nature", "outdoor": return .landscape
        case "sunset", "sunrise", "golden_hour": return .sunset
        case "architecture", "building": return .architecture
        case "sky", "cloud": return .sky
        case "water", "sea", "ocean", "river": return .water
        case "foliage", "plant", "flower", "tree": return .foliage
        case "night", "dark": return .night
        case "food": return .food
        case "macro": return .macro
        case "street", "urban": return .street
        default: return .general
        }
    }

    private static func parseCompositionRule(_ s: String) -> CompositionRule {
        return CompositionRule.match(from: s)
    }

    private static func parseColorGrade(_ s: String) -> AIColorGrade {
        switch s.lowercased() {
        case "softwarm": return .softwarm
        case "coolnatural", "cool_natural": return .coolnatural
        case "golden": return .golden
        case "tealorange", "teal_orange": return .tealOrange
        case "moody": return .moody
        case "vibrant": return .vibrant
        case "classic": return .classic
        case "cinematic", "cinematic_film": return .cinematic
        default: return .softwarm
        }
    }
}

// MARK: - Gemini Pro Darkroom Photo-Edit Parameter Engine (Direct 15-Slider + Selective HSL Calibration)

public struct GeminiDarkroomEditRecipe: Sendable, Equatable {
    public let exposureEV: Double        // -1.1 ... +1.1
    public let brilliance: Double        // -0.40 ... +0.55
    public let highlights: Double        // -0.75 ... +0.35
    public let shadows: Double           // -0.25 ... +0.65
    public let contrast: Double          // -0.28 ... +0.42
    public let brightness: Double        // -0.25 ... +0.30
    public let blackPoint: Double        // -0.18 ... +0.32
    public let whites: Double            // -0.28 ... +0.35
    public let warmth: Double            // -0.42 ... +0.42
    public let tint: Double              // -0.30 ... +0.30
    public let saturation: Double        // -0.25 ... +0.32
    public let vibrance: Double          // -0.20 ... +0.48
    public let sharpness: Double         // 0.0 ... 0.45
    public let clarity: Double           // 0.0 ... 0.40
    public let noiseReduction: Double    // 0.0 ... 0.42
    public let hslOrangeSat: Double      // -0.25 ... +0.25 (skin / warm wood)
    public let hslOrangeLum: Double      // -0.20 ... +0.25 (skin glow)
    public let hslBlueSat: Double        // -0.25 ... +0.35 (sky / water)
    public let hslBlueLum: Double        // -0.30 ... +0.20 (sky depth)
    public let hslGreenHue: Double       // -0.25 ... +0.25 (foliage richness)
    public let hslGreenSat: Double       // -0.25 ... +0.25
    public let summaryVI: String
    public let modelUsed: String
    public let latencyMs: Int

    /// Applies this calibrated Gemini Darkroom recipe onto `baseTools` scaled linearly by `intensity` (`0...1`),
    /// preserving the user's crop geometry and tone curves untouched.
    public func apply(to baseTools: PhotoToolsState, intensity: Double = 1.0) -> PhotoToolsState {
        let s = max(0.0, min(1.0, intensity))
        var out = baseTools
        out.exposureEV     = max(-2.0, min(2.0, baseTools.exposureEV + exposureEV * s))
        out.brilliance     = max(-1.0, min(1.0, baseTools.brilliance + brilliance * s))
        out.highlights     = max(-1.0, min(1.0, baseTools.highlights + highlights * s))
        out.shadows        = max(-1.0, min(1.0, baseTools.shadows + shadows * s))
        out.contrast       = max(-1.0, min(1.0, baseTools.contrast + contrast * s))
        out.brightness     = max(-1.0, min(1.0, baseTools.brightness + brightness * s))
        out.blackPoint     = max(-1.0, min(1.0, baseTools.blackPoint + blackPoint * s))
        out.whites         = max(-1.0, min(1.0, baseTools.whites + whites * s))
        out.warmth         = max(-1.0, min(1.0, baseTools.warmth + warmth * s))
        out.tint           = max(-1.0, min(1.0, baseTools.tint + tint * s))
        out.saturation     = max(-1.0, min(1.0, baseTools.saturation + saturation * s))
        out.vibrance       = max(-1.0, min(1.0, baseTools.vibrance + vibrance * s))
        out.sharpness      = max(0.0, min(1.0, baseTools.sharpness + sharpness * s))
        out.clarity        = max(0.0, min(1.0, baseTools.clarity + clarity * s))
        out.noiseReduction = max(0.0, min(1.0, baseTools.noiseReduction + noiseReduction * s))

        var hsl = baseTools.hsl
        hsl.orange = PhotoHSLBandValue(
            hue: hsl.orange.hue,
            saturation: hsl.orange.saturation + hslOrangeSat * s,
            luminance: hsl.orange.luminance + hslOrangeLum * s
        )
        hsl.blue = PhotoHSLBandValue(
            hue: hsl.blue.hue,
            saturation: hsl.blue.saturation + hslBlueSat * s,
            luminance: hsl.blue.luminance + hslBlueLum * s
        )
        hsl.green = PhotoHSLBandValue(
            hue: hsl.green.hue + hslGreenHue * s,
            saturation: hsl.green.saturation + hslGreenSat * s,
            luminance: hsl.green.luminance
        )
        out.hsl = hsl
        return out
    }
}

public extension GeminiService {
    private struct DarkroomPhotometricMeter: Sendable {
        let p05: Double
        let p25: Double
        let p50: Double
        let p75: Double
        let p95: Double
        let shadowClipPct: Double
        let highlightClipPct: Double
        let warmthCast: Double
        let greenCast: Double
        let meanSat: Double
        let noiseLevel: Double

        var promptSummary: String {
            String(
                format: "p05=%.2f p25=%.2f p50=%.2f p75=%.2f p95=%.2f | shadowClip=%.1f%% hlClip=%.1f%% | warmthCast=%+.2f (+yellow/-blue) greenCast=%+.2f (+green/-magenta) | meanSat=%.2f noise=%.3f",
                p05, p25, p50, p75, p95, shadowClipPct, highlightClipPct, warmthCast, greenCast, meanSat, noiseLevel
            )
        }
    }

    private static func measureDarkroomPhotometry(from cgImage: CGImage) -> DarkroomPhotometricMeter {
        let srcW = cgImage.width
        let srcH = cgImage.height
        guard srcW >= 8, srcH >= 8 else {
            return DarkroomPhotometricMeter(p05: 0.1, p25: 0.3, p50: 0.5, p75: 0.7, p95: 0.9, shadowClipPct: 0, highlightClipPct: 0, warmthCast: 0, greenCast: 0, meanSat: 0.3, noiseLevel: 0.02)
        }
        let maxSide = 160
        let longest = max(srcW, srcH)
        let scale = min(1.0, Double(maxSide) / Double(longest))
        let w = max(16, Int((Double(srcW) * scale).rounded()))
        let h = max(16, Int((Double(srcH) * scale).rounded()))
        var raw = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

        let ok: Bool = raw.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: bitmapInfo) else {
                return false
            }
            ctx.interpolationQuality = .medium
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else {
            return DarkroomPhotometricMeter(p05: 0.1, p25: 0.3, p50: 0.5, p75: 0.7, p95: 0.9, shadowClipPct: 0, highlightClipPct: 0, warmthCast: 0, greenCast: 0, meanSat: 0.3, noiseLevel: 0.02)
        }

        let count = w * h
        var hist = [Int](repeating: 0, count: 256)
        var lumas = [Double](repeating: 0, count: count)
        var sumR = 0.0, sumG = 0.0, sumB = 0.0, sumSat = 0.0
        var shadowClip = 0, hlClip = 0

        for i in 0..<count {
            let p = i * 4
            let r = Double(raw[p]) / 255.0
            let g = Double(raw[p + 1]) / 255.0
            let b = Double(raw[p + 2]) / 255.0
            let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
            lumas[i] = y
            let bin = max(0, min(255, Int((y * 255.0).rounded())))
            hist[bin] += 1
            if bin <= 5 { shadowClip += 1 }
            if bin >= 250 { hlClip += 1 }
            sumR += r; sumG += g; sumB += b
            let mx = max(r, max(g, b))
            let mn = min(r, min(g, b))
            if mx > 1e-4 { sumSat += (mx - mn) / mx }
        }

        func percentile(_ q: Double) -> Double {
            let target = Int(Double(count) * q)
            var acc = 0
            for b in 0..<256 {
                acc += hist[b]
                if acc >= target { return Double(b) / 255.0 }
            }
            return 1.0
        }

        var hpSum = 0.0
        var hpCnt = 0
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let idx = y * w + x
                let nbr = 0.25 * (lumas[idx - 1] + lumas[idx + 1] + lumas[idx - w] + lumas[idx + w])
                hpSum += abs(lumas[idx] - nbr)
                hpCnt += 1
            }
        }

        let invN = 1.0 / Double(max(1, count))
        let meanR = sumR * invN
        let meanG = sumG * invN
        let meanB = sumB * invN
        let meanY = max(0.08, 0.2126 * meanR + 0.7152 * meanG + 0.0722 * meanB)

        return DarkroomPhotometricMeter(
            p05: percentile(0.05),
            p25: percentile(0.25),
            p50: percentile(0.50),
            p75: percentile(0.75),
            p95: percentile(0.95),
            shadowClipPct: Double(shadowClip) * invN * 100.0,
            highlightClipPct: Double(hlClip) * invN * 100.0,
            warmthCast: (meanR - meanB) / meanY,
            greenCast: (meanG - 0.5 * (meanR + meanB)) / meanY,
            meanSat: sumSat * invN,
            noiseLevel: hpCnt > 0 ? (hpSum / Double(hpCnt)) : 0.02
        )
    }

    /// Analyzes a photograph with Gemini Vision + exact photometric histogram telemetry and returns
    /// physically calibrated Darkroom slider values (15 scalar tools + 3 selective HSL bands).
    /// Runs on Gemini Free Tier (`gemini-3.5-flash-lite` -> `gemini-3.1-flash-lite`) with strict JSON schema.
    public func analyzeDarkroomPhotoEdit(image: CGImage) async -> GeminiDarkroomEditRecipe? {
        guard NetworkMonitor.shared.checkConnection().isConnected else { return nil }
        let googleKey = googleGeminiAPIKey()
        guard !googleKey.isEmpty else { return nil }

        let startTime = Date()
        let meter = Self.measureDarkroomPhotometry(from: image)

        // Encode 768px JPEG off main actor
        guard let jpegData = Self.encodeDarkroomAnalysisJPEG(image, maxSide: 768, quality: 0.82) else {
            return nil
        }

        let prompt = """
        You are a master editorial photo retoucher and Leica / Capture One colorist.
        Inspect this photograph together with its exact measured photometric histogram:
        METER: \(meter.promptSummary)

        Return physically calibrated non-destructive Darkroom slider adjustments that visibly elevate clarity, lighting depth, white balance accuracy, and color harmony while keeping an authentic photographic look (ZERO cheap HDR glow, ZERO clipped skin, ZERO muddy shadows).

        CALIBRATION RULES (ALL numeric values MUST be in the exact unit range below; 0.0 = unchanged; NEVER use -100..100):
        1. WHITE BALANCE (`warmth` in -0.42..+0.42, `tint` in -0.30..+0.30):
           - If indoor artificial/tungsten lighting creates an unwanted yellow/amber cast (`warmthCast > 0.14` and NOT an intentional sunset/candlelight scene), neutralize cleanly with negative `warmth` (-0.12..-0.34).
           - If cool overcast/shade (`warmthCast < -0.10`), add natural warmth (+0.08..+0.26).
           - If fluorescent green cast (`greenCast > 0.06`), counter with positive `tint` (+0.06..+0.22); if magenta cast (`greenCast < -0.06`), counter with negative `tint` (-0.06..-0.20).
        2. EXPOSURE & TONAL DEPTH (`exposure_ev` -1.1..+1.1, `brilliance` -0.40..+0.55, `highlights` -0.75..+0.35, `shadows` -0.25..+0.65, `contrast` -0.28..+0.42, `brightness` -0.25..+0.30, `black_point` -0.18..+0.32, `whites` -0.28..+0.35):
           - Aim for luminous, sculpted midtones (`p50` around 0.44..0.54). If underexposed (`p50 < 0.38`), lift `exposure_ev` (+0.15..+0.55) + `shadows` (+0.15..+0.45) + `brilliance` (+0.12..+0.35).
           - Protect specular highlights on glass, skies, clouds, windows, and skin by pulling `highlights` negative (-0.15..-0.60) whenever `p95 > 0.84` or `hlClip > 0.5%`.
           - Anchor true dark blacks with subtle `black_point` (+0.04..+0.18) and `contrast` (+0.06..+0.28) so lifting shadows never looks flat or washed out.
           - Keep combined exposure + brightness + shadows balanced (never overexpose bright walls or faces).
        3. COLOR & SKIN PROTECTION (`saturation` -0.25..+0.32, `vibrance` -0.20..+0.48, `hsl_orange_sat` -0.25..+0.25, `hsl_orange_lum` -0.20..+0.25, `hsl_blue_sat` -0.25..+0.35, `hsl_blue_lum` -0.30..+0.20, `hsl_green_hue` -0.25..+0.25, `hsl_green_sat` -0.25..+0.25):
           - Prefer `vibrance` (+0.08..+0.34) over raw `saturation` (keep `saturation` moderate -0.05..+0.16).
           - On portraits/skin: keep `hsl_orange_sat` neutral/slightly gentle (-0.08..+0.04) and `hsl_orange_lum` (+0.04..+0.14) for clean luminous skin.
           - On skies/water: deepen gracefully (`hsl_blue_lum` -0.05..-0.18, `hsl_blue_sat` +0.05..+0.22).
           - On foliage/nature: refine yellow-green cast toward deep film emerald (`hsl_green_hue` +0.05..+0.18).
        4. OPTICAL DETAIL (`sharpness` 0.0..0.45, `clarity` 0.0..0.40, `noise_reduction` 0.0..0.42):
           - Add crisp micro-contrast (`clarity` 0.10..0.28, `sharpness` 0.12..0.32) for glass, architecture, food, and still life; stay gentler (`clarity` <= 0.14) on human faces.
           - Apply `noise_reduction` (0.14..0.34) ONLY when `noise > 0.032` or dim indoor/night ISO grain is visible; otherwise keep `0.0..0.08`.
        5. `summary_vi`: Concise natural Vietnamese description (6-14 words) of what you corrected.
        """

        let schema: [String: Any] = [
            "type": "OBJECT",
            "properties": [
                "exposure_ev":     ["type": "NUMBER"],
                "brilliance":      ["type": "NUMBER"],
                "highlights":      ["type": "NUMBER"],
                "shadows":         ["type": "NUMBER"],
                "contrast":        ["type": "NUMBER"],
                "brightness":      ["type": "NUMBER"],
                "black_point":     ["type": "NUMBER"],
                "whites":          ["type": "NUMBER"],
                "warmth":          ["type": "NUMBER"],
                "tint":            ["type": "NUMBER"],
                "saturation":      ["type": "NUMBER"],
                "vibrance":        ["type": "NUMBER"],
                "sharpness":       ["type": "NUMBER"],
                "clarity":         ["type": "NUMBER"],
                "noise_reduction": ["type": "NUMBER"],
                "hsl_orange_sat":  ["type": "NUMBER"],
                "hsl_orange_lum":  ["type": "NUMBER"],
                "hsl_blue_sat":    ["type": "NUMBER"],
                "hsl_blue_lum":    ["type": "NUMBER"],
                "hsl_green_hue":   ["type": "NUMBER"],
                "hsl_green_sat":   ["type": "NUMBER"],
                "summary_vi":      ["type": "STRING"]
            ],
            "required": [
                "exposure_ev", "brilliance", "highlights", "shadows", "contrast",
                "brightness", "black_point", "whites", "warmth", "tint",
                "saturation", "vibrance", "sharpness", "clarity", "noise_reduction",
                "summary_vi"
            ]
        ]

        let payload: [String: Any] = [
            "contents": [
                [
                    "parts": [
                        ["text": prompt],
                        ["inlineData": ["mimeType": "image/jpeg", "data": jpegData.base64EncodedString()]]
                    ]
                ]
            ],
            "generationConfig": [
                "temperature": 0.12,
                "topP": 0.85,
                "maxOutputTokens": 512,
                "responseMimeType": "application/json",
                "responseSchema": schema,
                "mediaResolution": "MEDIA_RESOLUTION_MEDIUM"
            ]
        ]

        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12.0
        config.timeoutIntervalForResource = 18.0
        config.waitsForConnectivity = false
        let tempSession = URLSession(configuration: config)
        defer { tempSession.finishTasksAndInvalidate() }

        let models = [
            "gemini-3.5-flash-lite",
            "gemini-3.1-flash-lite",
            "gemini-flash-lite-latest",
            "gemini-3.6-flash"
        ]
        for model in models {
            if Task.isCancelled { return nil }
            guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent") else {
                continue
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(googleKey, forHTTPHeaderField: "x-goog-api-key")
            req.httpBody = body

            do {
                let (data, response) = try await tempSession.data(for: req)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    continue
                }
                guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let candidates = root["candidates"] as? [[String: Any]],
                      let content = candidates.first?["content"] as? [String: Any],
                      let parts = content["parts"] as? [[String: Any]] else {
                    continue
                }
                let rawText = parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
                let latencyMs = Int(Date().timeIntervalSince(startTime) * 1000.0)
                if let parsed = Self.parseDarkroomEditRecipeJSON(rawText, modelUsed: model, latencyMs: latencyMs) {
                    CameraLogger.success(
                        "Gemini Darkroom Auto-Edit [\(model)] · \(latencyMs)ms · EV=\(String(format: "%+.2f", parsed.exposureEV)) WB=\(String(format: "%+.2f", parsed.warmth)) HL=\(String(format: "%+.2f", parsed.highlights)) SH=\(String(format: "%+.2f", parsed.shadows)) CT=\(String(format: "%+.2f", parsed.contrast)) · \(parsed.summaryVI)",
                        category: .ai
                    )
                    return parsed
                }
            } catch {
                if error is CancellationError { return nil }
                CameraLogger.warning("Gemini Darkroom Auto-Edit [\(model)] fallback: \(error.localizedDescription)", category: .ai)
            }
        }
        return nil
    }

    private static func parseDarkroomEditRecipeJSON(
        _ rawText: String,
        modelUsed: String,
        latencyMs: Int
    ) -> GeminiDarkroomEditRecipe? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let jsonText: String
        if let first = trimmed.firstIndex(of: "{"), let last = trimmed.lastIndex(of: "}"), first <= last {
            jsonText = String(trimmed[first...last])
        } else {
            jsonText = trimmed
        }
        guard let data = jsonText.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        func norm(_ key: String, _ lo: Double, _ hi: Double, allowHundredScale: Bool = true) -> Double {
            var v = Double(parseFloat(dict[key], defaultVal: 0.0))
            guard v.isFinite else { return 0.0 }
            if allowHundredScale && abs(v) > 2.2 {
                v /= 100.0
            }
            return max(lo, min(hi, v))
        }

        var exposure = norm("exposure_ev", -1.1, 1.1)
        var brightness = norm("brightness", -0.25, 0.30)
        // Anti-overcooking cap: prevent stacking extreme exposure + brightness simultaneously
        if exposure + brightness > 1.05 {
            brightness = max(-0.25, 1.05 - exposure)
        } else if exposure + brightness < -1.05 {
            brightness = min(0.30, -1.05 - exposure)
        }
        exposure = max(-1.1, min(1.1, exposure))

        let summary = ((dict["summary_vi"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return GeminiDarkroomEditRecipe(
            exposureEV: exposure,
            brilliance: norm("brilliance", -0.40, 0.55),
            highlights: norm("highlights", -0.75, 0.35),
            shadows: norm("shadows", -0.25, 0.65),
            contrast: norm("contrast", -0.28, 0.42),
            brightness: brightness,
            blackPoint: norm("black_point", -0.18, 0.32),
            whites: norm("whites", -0.28, 0.35),
            warmth: norm("warmth", -0.42, 0.42),
            tint: norm("tint", -0.30, 0.30),
            saturation: norm("saturation", -0.25, 0.32),
            vibrance: norm("vibrance", -0.20, 0.48),
            sharpness: norm("sharpness", 0.0, 0.45),
            clarity: norm("clarity", 0.0, 0.40),
            noiseReduction: norm("noise_reduction", 0.0, 0.42),
            hslOrangeSat: norm("hsl_orange_sat", -0.25, 0.25),
            hslOrangeLum: norm("hsl_orange_lum", -0.20, 0.25),
            hslBlueSat: norm("hsl_blue_sat", -0.25, 0.35),
            hslBlueLum: norm("hsl_blue_lum", -0.30, 0.20),
            hslGreenHue: norm("hsl_green_hue", -0.25, 0.25),
            hslGreenSat: norm("hsl_green_sat", -0.25, 0.25),
            summaryVI: summary.isEmpty ? "Gemini đã cân chỉnh ánh sáng & màu sắc" : summary,
            modelUsed: modelUsed,
            latencyMs: latencyMs
        )
    }

    private static func encodeDarkroomAnalysisJPEG(_ cgImage: CGImage, maxSide: Int, quality: CGFloat) -> Data? {
        let w = cgImage.width
        let h = cgImage.height
        guard w >= 8, h >= 8 else { return nil }
        let longest = max(w, h)
        let tw: Int
        let th: Int
        if longest > maxSide {
            let s = Double(maxSide) / Double(longest)
            tw = max(8, Int((Double(w) * s).rounded()))
            th = max(8, Int((Double(h) * s).rounded()))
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
        return UIImage(cgImage: resized).jpegData(compressionQuality: quality)
    }
}
