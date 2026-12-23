import Foundation
import SwiftUI
import UIKit

enum TersoTab: Int, Hashable {
    case translate = 0
    case camera = 1
    case conversation = 2
    case history = 3
}

enum TranslationEngine: String, CaseIterable, Identifiable, Codable, Sendable {
    case appleIntelligence
    case systemTranslation
    case customModel

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .appleIntelligence: "Apple 智能"
        case .systemTranslation: "系统翻译"
        case .customModel: "AI"
        }
    }

    var orderListName: String {
        switch self {
        case .customModel: "云端 AI"
        case .appleIntelligence: "Apple 智能"
        case .systemTranslation: "系统翻译"
        }
    }

    var systemIconName: String {
        switch self {
        case .customModel: "sparkles"
        case .appleIntelligence: UIImage(systemName: "apple.intelligence") != nil ? "apple.intelligence" : "brain"
        case .systemTranslation: UIImage(systemName: "translate") != nil ? "translate" : "character.bubble"
        }
    }

    var dotColor: Color {
        switch self {
        case .appleIntelligence: TersoTheme.engineAppleAI
        case .systemTranslation: TersoTheme.engineSystem
        case .customModel: TersoTheme.engineCustom
        }
    }

    var uiDotColor: UIColor {
        switch self {
        case .appleIntelligence: TersoTheme.uiEngineAppleAI
        case .systemTranslation: TersoTheme.uiEngineSystem
        case .customModel: TersoTheme.uiEngineCustom
        }
    }
}

/// Retained only for SwiftData backward compatibility on `TranslationRecord`.
enum TranslationTone: String, CaseIterable, Identifiable, Codable, Sendable {
    case natural
    case formal
    case casual

    var id: String { rawValue }
}

/// Dynamic model reasoning effort level driven by provider/model metadata.
/// Preserves arbitrary provider-returned effort strings (e.g. `xhigh`, `max`, `ultra`)
/// instead of hardcoding a fixed closed enum.
struct ReasoningEffort: RawRepresentable, Codable, Hashable, Identifiable, Sendable {
    let rawValue: String

    var id: String { rawValue }

    init(rawValue: String) {
        self.rawValue = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static let none = ReasoningEffort(rawValue: "none")
    static let minimal = ReasoningEffort(rawValue: "minimal")
    static let low = ReasoningEffort(rawValue: "low")
    static let medium = ReasoningEffort(rawValue: "medium")
    static let high = ReasoningEffort(rawValue: "high")
    static let xhigh = ReasoningEffort(rawValue: "xhigh")
    static let max = ReasoningEffort(rawValue: "max")
    static let ultra = ReasoningEffort(rawValue: "ultra")

    var displayName: String {
        switch rawValue {
        case "none", "off", "disabled": "关闭"
        case "minimal": "最低"
        case "low": "低"
        case "medium": "中"
        case "high": "高"
        case "xhigh", "extra_high", "extra-high": "超高"
        case "max", "maximum": "最大"
        case "ultra": "极致"
        default: rawValue.capitalized
        }
    }

    /// Graceful fallback when a reasoning model rejects `none` or `minimal` with HTTP 400.
    var fallbackWhenRejected: ReasoningEffort? {
        switch rawValue {
        case "none", "minimal": .low
        case "max", "ultra", "xhigh": .high
        default: nil
        }
    }

    /// Fallback supported levels when a provider's `/models` API does not enumerate per-level strings.
    static func inferredLevels(forModelID modelID: String) -> (supported: [ReasoningEffort], defaultLevel: ReasoningEffort?) {
        let lower = modelID.lowercased()
        // Legacy non-reasoning models
        if lower.contains("gpt-4o") || lower.contains("gpt-4.1") || lower.contains("gpt-3.5")
            || lower.contains("claude-3.5") || lower.contains("gemini-1.5") || lower.contains("gemini-2.0-flash") {
            return ([], nil)
        }
        if lower.contains("gpt-6") || lower.contains("gpt-5") {
            return ([.none, .minimal, .low, .medium, .high, .xhigh, .max], .low)
        }
        if lower.contains("/o3") || lower.contains("/o4") || lower.hasPrefix("o3") || lower.hasPrefix("o4") || lower.hasPrefix("o1") {
            return ([.low, .medium, .high, .xhigh], .low)
        }
        if lower.contains("claude") {
            return ([.none, .low, .medium, .high, .xhigh, .max], .low)
        }
        if lower.contains("gemini") {
            return ([.none, .minimal, .low, .medium, .high, .xhigh], .low)
        }
        if lower.contains("deepseek") {
            return ([.none, .low, .medium, .high], .none)
        }
        return ([.none, .low, .medium, .high], .low)
    }
}

enum AIProviderChannel: String, CaseIterable, Identifiable, Codable, Sendable {
    case chatGPT
    case openRouter
    case manualProfile

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .chatGPT: "ChatGPT"
        case .openRouter: "OpenRouter"
        case .manualProfile: "手动密钥模型"
        }
    }
}

enum AITimeoutOption: Double, CaseIterable, Identifiable, Sendable {
    case fast = 2.0
    case balanced = 3.5
    case patient = 5.0
    case extended = 8.0
    case deep = 15.0

    var id: Double { rawValue }

    var displayName: String {
        switch self {
        case .fast: "2 秒"
        case .balanced: "3.5 秒"
        case .patient: "5 秒"
        case .extended: "8 秒"
        case .deep: "15 秒"
        }
    }
}

enum OAuthAccountState: Equatable, Sendable {
    case disconnected
    case authenticating
    case connected(subtitle: String?)
    case expired

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

struct RemoteModelDescriptor: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let displayName: String
    let supportsVision: Bool
    let supportsReasoning: Bool
    let supportedReasoningLevels: [ReasoningEffort]
    let defaultReasoningLevel: ReasoningEffort?

    init(
        id: String,
        displayName: String,
        supportsVision: Bool = true,
        supportsReasoning: Bool = true,
        supportedReasoningLevels: [ReasoningEffort] = [],
        defaultReasoningLevel: ReasoningEffort? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.supportsVision = supportsVision
        self.supportsReasoning = supportsReasoning
        self.supportedReasoningLevels = supportedReasoningLevels
        self.defaultReasoningLevel = defaultReasoningLevel
    }
}

struct OpenRouterModelOption: Identifiable, Hashable, Sendable {
    let id: String
    let displayName: String
    let supportsVision: Bool

    init(id: String, displayName: String, supportsVision: Bool = true) {
        self.id = id
        self.displayName = displayName
        self.supportsVision = supportsVision
    }

    /// Live-verified December 2026 OpenRouter flagship & fast model catalog (also refreshable online).
    static let textPresets: [OpenRouterModelOption] = [
        OpenRouterModelOption(id: "openai/gpt-6.2-sol", displayName: "GPT-6.2 Sol"),
        OpenRouterModelOption(id: "openai/gpt-6.1-terra", displayName: "GPT-6.1 Terra"),
        OpenRouterModelOption(id: "openai/gpt-6-luna", displayName: "GPT-6 Luna"),
        OpenRouterModelOption(id: "openai/gpt-6.3-astra", displayName: "GPT-6.3 Astra"),
        OpenRouterModelOption(id: "google/gemini-3.5-flash", displayName: "Gemini 3.5 Flash"),
        OpenRouterModelOption(id: "google/gemini-helium", displayName: "Gemini Helium"),
        OpenRouterModelOption(id: "deepseek/deepseek-v4.1-flash-1214", displayName: "DeepSeek V4.1 Flash"),
        OpenRouterModelOption(id: "anthropic/claude-sonnet-5.6", displayName: "Claude Sonnet 5.6"),
        OpenRouterModelOption(id: "anthropic/claude-haiku-5.5", displayName: "Claude Haiku 5.5"),
        OpenRouterModelOption(id: "anthropic/claude-opus-5.6", displayName: "Claude Opus 5.6"),
    ]

    static let visionPresets: [OpenRouterModelOption] = [
        OpenRouterModelOption(id: "openai/gpt-6.1-terra", displayName: "GPT-6.1 Terra"),
        OpenRouterModelOption(id: "openai/gpt-6.2-sol", displayName: "GPT-6.2 Sol"),
        OpenRouterModelOption(id: "openai/gpt-6.3-astra", displayName: "GPT-6.3 Astra"),
        OpenRouterModelOption(id: "google/gemini-3.5-flash", displayName: "Gemini 3.5 Flash"),
        OpenRouterModelOption(id: "google/gemini-helium", displayName: "Gemini Helium"),
        OpenRouterModelOption(id: "deepseek/deepseek-v4.1-flash-1214", displayName: "DeepSeek V4.1 Flash"),
        OpenRouterModelOption(id: "anthropic/claude-sonnet-5.6", displayName: "Claude Sonnet 5.6"),
        OpenRouterModelOption(id: "anthropic/claude-opus-5.6", displayName: "Claude Opus 5.6"),
    ]

    static func displayName(for modelID: String) -> String {
        if let match = (textPresets + visionPresets).first(where: { $0.id == modelID }) {
            return match.displayName
        }
        return modelID.split(separator: "/").last.map(String.init) ?? modelID
    }
}

enum ModelPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case openAI
    case gemini
    case deepSeek
    case openRouter
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .openAI: "OpenAI"
        case .gemini: "Gemini"
        case .deepSeek: "DeepSeek"
        case .openRouter: "OpenRouter"
        case .custom: "自定义"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .openAI: "https://api.openai.com/v1"
        case .gemini: "https://generativelanguage.googleapis.com/v1beta/openai"
        case .deepSeek: "https://api.deepseek.com/v1"
        case .openRouter: "https://openrouter.ai/api/v1"
        case .custom: ""
        }
    }

    /// Official December 2026 fast/balanced defaults verified against provider documentation.
    var defaultModelName: String {
        switch self {
        case .openAI: "gpt-6.2-sol"
        case .gemini: "gemini-3.5-flash"
        case .deepSeek: "deepseek-flash"
        case .openRouter: "openai/gpt-6.2-sol"
        case .custom: ""
        }
    }

    var defaultVisionModelName: String {
        switch self {
        case .openAI: "gpt-6.1-terra"
        case .gemini: "gemini-3.5-flash"
        case .deepSeek: "deepseek-flash"
        case .openRouter: "openai/gpt-6.1-terra"
        case .custom: ""
        }
    }

    var defaultProfileName: String {
        switch self {
        case .openAI: "OpenAI"
        case .gemini: "Gemini"
        case .deepSeek: "DeepSeek"
        case .openRouter: "OpenRouter"
        case .custom: "常用模型"
        }
    }
}

/// Model configuration metadata persisted in UserDefaults.
/// The API key is NEVER stored here — it lives exclusively in KeychainStore keyed by `id`.
struct ModelProfile: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var preset: ModelPreset
    var baseURL: String
    var modelName: String
    var visionModelName: String?
    var createdAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        preset: ModelPreset,
        baseURL: String,
        modelName: String,
        visionModelName: String? = nil,
        createdAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.preset = preset
        self.baseURL = baseURL
        self.modelName = modelName
        self.visionModelName = visionModelName
        self.createdAt = createdAt
    }

    var effectiveVisionModelName: String {
        let trimmed = visionModelName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? modelName : trimmed
    }

    var subtitle: String {
        modelName
    }

    var badgeText: String {
        name
    }
}

/// Unified resolved cloud AI endpoint used by text translation and menu vision analysis.
struct ResolvedAICredential: Sendable {
    enum Transport: Sendable {
        case openAIChatCompletions(baseURL: String)
        case openAIResponsesAPI
    }

    let channel: AIProviderChannel
    let badgeLabel: String
    let transport: Transport
    let bearerToken: String
    let textModel: String
    let visionModel: String
    let reasoningEffort: ReasoningEffort?
    let extraHeaders: [String: String]
}

enum AppleIntelligenceAvailability: Equatable, Sendable {
    case availableOnDevice
    case availablePrivateCloud
    case deviceNotEligible
    case notEnabled
    case modelNotReady

    var isAvailable: Bool {
        switch self {
        case .availableOnDevice, .availablePrivateCloud: true
        case .deviceNotEligible, .notEnabled, .modelNotReady: false
        }
    }

    var settingsStatusText: String {
        switch self {
        case .availableOnDevice, .availablePrivateCloud: "可用"
        case .deviceNotEligible: "不支持"
        case .notEnabled: "未开启"
        case .modelNotReady: "准备中"
        }
    }

    var canvasBadgeText: String {
        switch self {
        case .availableOnDevice: "Apple 智能"
        case .availablePrivateCloud: "Apple 智能"
        case .deviceNotEligible: "不可用"
        case .notEnabled: "未开启"
        case .modelNotReady: "准备中"
        }
    }

    var unavailableTitle: String {
        switch self {
        case .deviceNotEligible: "不支持 Apple 智能"
        case .notEnabled: "Apple 智能未开启"
        case .modelNotReady: "Apple 智能准备中"
        case .availableOnDevice, .availablePrivateCloud: ""
        }
    }
}

struct TranslationOutput: Equatable, Sendable {
    var translatedText: String
    var pronunciation: String?
    var usageNote: String?
    var isDebugFixture: Bool = false
}

enum TranslationFailure: LocalizedError, Equatable, Sendable {
    case unconfiguredCustomModel
    case unauthorized
    case notFound
    case rateLimited
    case networkTimeout
    case incompatibleResponse
    case appleIntelligenceUnavailable(AppleIntelligenceAvailability)
    case systemTranslationUnavailable(String)
    case customMessage(String)

    var errorDescription: String? {
        switch self {
        case .unconfiguredCustomModel:
            "未配置模型"
        case .unauthorized:
            "密钥无效或无权限"
        case .notFound:
            "接口或模型不存在"
        case .rateLimited:
            "请求受限或额度不足"
        case .networkTimeout:
            "连接超时"
        case .incompatibleResponse:
            "返回格式不兼容"
        case .appleIntelligenceUnavailable(let status):
            status.unavailableTitle
        case .systemTranslationUnavailable(let detail):
            detail
        case .customMessage(let detail):
            detail
        }
    }

    var connectionTestMessage: String {
        errorDescription ?? "连接失败"
    }
}

enum ConnectionTestResult: Equatable, Sendable {
    case idle
    case testing
    case success(milliseconds: Int)
    case failure(String)
}

struct ConversationTurn: Identifiable, Equatable, Sendable {
    enum SpeakerSide: Sendable {
        case top
        case bottom
    }

    let id: UUID
    let side: SpeakerSide
    let sourceLanguageCode: String
    let targetLanguageCode: String
    let sourceText: String
    var translatedText: String
    var isStreaming: Bool
    let createdAt: Date

    init(
        id: UUID = UUID(),
        side: SpeakerSide,
        sourceLanguageCode: String,
        targetLanguageCode: String,
        sourceText: String,
        translatedText: String = "",
        isStreaming: Bool = false,
        createdAt: Date = .now
    ) {
        self.id = id
        self.side = side
        self.sourceLanguageCode = sourceLanguageCode
        self.targetLanguageCode = targetLanguageCode
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.isStreaming = isStreaming
        self.createdAt = createdAt
    }
}
