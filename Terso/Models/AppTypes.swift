import Foundation
import SwiftUI

enum TersoTab: Hashable {
    case translate
    case conversation
    case phrasebook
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
        case .customModel: "自定义模型"
        }
    }

    var dotColor: Color {
        switch self {
        case .appleIntelligence: TersoTheme.engineAppleAI
        case .systemTranslation: TersoTheme.engineSystem
        case .customModel: TersoTheme.engineCustom
        }
    }
}

enum TranslationTone: String, CaseIterable, Identifiable, Codable, Sendable {
    case natural
    case formal
    case casual

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .natural: "自然"
        case .formal: "正式"
        case .casual: "口语"
        }
    }

    var promptInstruction: String {
        switch self {
        case .natural: "Use natural, idiomatic phrasing suitable for everyday communication."
        case .formal: "Use polite, refined, formal phrasing suitable for business or respectful contexts."
        case .casual: "Use relaxed, conversational, spoken phrasing suitable for friends or casual chat."
        }
    }
}

enum ModelPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case deepSeek
    case openAI
    case openRouter
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .openAI: "OpenAI"
        case .openRouter: "OpenRouter"
        case .deepSeek: "DeepSeek"
        case .custom: "自定义"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .openAI: "https://api.openai.com/v1"
        case .openRouter: "https://openrouter.ai/api/v1"
        case .deepSeek: "https://api.deepseek.com/v1"
        case .custom: ""
        }
    }

    var defaultModelName: String {
        switch self {
        case .openAI: "gpt-4o-mini"
        case .openRouter: "openai/gpt-4o-mini"
        case .deepSeek: "deepseek-chat"
        case .custom: ""
        }
    }

    var defaultProfileName: String {
        switch self {
        case .openAI: "OpenAI 常用"
        case .openRouter: "OpenRouter"
        case .deepSeek: "常用模型"
        case .custom: "自定义模型"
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
    var createdAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        preset: ModelPreset,
        baseURL: String,
        modelName: String,
        createdAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.preset = preset
        self.baseURL = baseURL
        self.modelName = modelName
        self.createdAt = createdAt
    }

    var subtitle: String {
        if preset == .custom {
            return modelName
        }
        return "\(preset.displayName) · \(modelName)"
    }

    var badgeText: String {
        if preset == .custom || name.localizedCaseInsensitiveContains(preset.displayName) {
            return name
        }
        return "\(name) · \(preset.displayName)"
    }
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
        case .deviceNotEligible: "此设备不支持"
        case .notEnabled: "尚未开启"
        case .modelNotReady: "模型准备中"
        }
    }

    var canvasBadgeText: String {
        switch self {
        case .availableOnDevice: "端侧运行"
        case .availablePrivateCloud: "私密云端"
        case .deviceNotEligible, .notEnabled, .modelNotReady: "暂不可用"
        }
    }

    var unavailableTitle: String {
        switch self {
        case .deviceNotEligible: "此设备不支持 Apple 智能"
        case .notEnabled: "Apple 智能尚未开启"
        case .modelNotReady: "Apple 智能准备中"
        case .availableOnDevice, .availablePrivateCloud: ""
        }
    }

    var unavailableMessage: String {
        switch self {
        case .deviceNotEligible: "你可以继续使用系统翻译或自定义模型。"
        case .notEnabled: "在系统「设置」中开启 Apple 智能后即可使用。"
        case .modelNotReady: "系统正在下载所需模型，请稍后再试。"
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
            "尚未配置自定义模型"
        case .unauthorized:
            "访问密钥无效或没有权限，请检查模型配置。"
        case .notFound:
            "找不到指定的接口或模型，请检查模型配置。"
        case .rateLimited:
            "当前请求受限或额度不足，请稍后再试。"
        case .networkTimeout:
            "网络不稳定或连接超时，请稍后重试。"
        case .incompatibleResponse:
            "未能解析模型返回的内容，请检查接口兼容性。"
        case .appleIntelligenceUnavailable(let status):
            status.unavailableTitle
        case .systemTranslationUnavailable(let detail):
            detail
        case .customMessage(let detail):
            detail
        }
    }

    var connectionTestMessage: String {
        switch self {
        case .unauthorized:
            "访问密钥无效或没有权限，请核对后重试。"
        case .notFound:
            "找不到该接口或模型，请检查接口地址与模型名称。"
        case .rateLimited:
            "请求过于频繁或账号额度不足，请稍后再试。"
        case .networkTimeout:
            "连接超时，请检查网络或接口地址。"
        case .incompatibleResponse:
            "接口返回格式不兼容，请确认兼容 OpenAI 对话格式。"
        default:
            errorDescription ?? "连接失败，请稍后重试。"
        }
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
