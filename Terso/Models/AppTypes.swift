import Foundation
import SwiftUI
import UIKit

enum TersoTab: Int, Hashable {
    case translate = 0
    case conversation = 1
    case phrasebook = 2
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

    var uiDotColor: UIColor {
        switch self {
        case .appleIntelligence: TersoTheme.uiEngineAppleAI
        case .systemTranslation: TersoTheme.uiEngineSystem
        case .customModel: TersoTheme.uiEngineCustom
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
        modelName
    }

    var badgeText: String {
        name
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
        case .deviceNotEligible: "不支持"
        case .notEnabled: "未开启"
        case .modelNotReady: "准备中"
        }
    }

    var canvasBadgeText: String {
        switch self {
        case .availableOnDevice: "端侧"
        case .availablePrivateCloud: "私密云端"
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
