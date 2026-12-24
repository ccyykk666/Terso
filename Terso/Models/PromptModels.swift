import Foundation

enum PromptTarget: String, CaseIterable, Identifiable, Codable, Sendable {
    case appleIntelligence
    case cloudAI
    case menuVision

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .appleIntelligence: "Apple 智能翻译"
        case .cloudAI: "云端 AI 翻译"
        case .menuVision: "AI 菜单解析"
        }
    }

    var shortName: String {
        switch self {
        case .appleIntelligence: "Apple 智能"
        case .cloudAI: "云端 AI"
        case .menuVision: "菜单解析"
        }
    }

    var defaultTemplate: String {
        switch self {
        case .appleIntelligence:
            return """
            You are Terso. {sourceClause}. Translate the user's text faithfully and naturally into {target}. Output only the translation.
            """
        case .cloudAI:
            return """
            You are Terso, a concise and idiomatic translator. {sourceClause} and translate into {target} using natural, idiomatic phrasing. {formatRules}
            """
        case .menuVision:
            return """
            Translate every dish name faithfully and naturally into {target}, preserving the menu's original category sections (such as mains, sides, add-ons, or drinks). Copy the printed original dish name and exact numeric price verbatim from the menu. Never invent dishes or include restaurant names/signs.
            """
        }
    }

    var availablePlaceholders: [String] {
        switch self {
        case .appleIntelligence:
            ["{sourceClause}", "{source}", "{target}"]
        case .cloudAI:
            ["{sourceClause}", "{source}", "{target}", "{formatRules}"]
        case .menuVision:
            ["{target}"]
        }
    }

    static func render(
        template: String,
        source: TranslationLanguage? = nil,
        target: TranslationLanguage,
        includeUsageNote: Bool = false
    ) -> String {
        let sourceLanguageName = source.map { $0.isAutoDetect ? "Auto Detect" : $0.englishName } ?? "Auto Detect"
        let sourceClause: String
        if let source {
            sourceClause = source.isAutoDetect
                ? "Detect the source language automatically"
                : "The source language is \(source.englishName)"
        } else {
            sourceClause = "Detect the source language automatically"
        }

        var formatRules = "Output ONLY the translation first with no prefix or quotes."
        if target.supportsPronunciation {
            formatRules += " On a new line starting with [PRON] provide concise romanization or reading for the translation."
        }
        if includeUsageNote {
            formatRules += " On a new line starting with [NOTE] provide 1-2 brief sentences in Simplified Chinese explaining nuance or natural idiomatic usage."
        }

        let allowedTags = MenuDishItem.allowedTags.sorted().joined(separator: "、")

        return template
            .replacingOccurrences(of: "{sourceLanguage}", with: sourceLanguageName)
            .replacingOccurrences(of: "{source}", with: sourceLanguageName)
            .replacingOccurrences(of: "{sourceClause}", with: sourceClause)
            .replacingOccurrences(of: "{targetLanguage}", with: target.englishName)
            .replacingOccurrences(of: "{target}", with: target.englishName)
            .replacingOccurrences(of: "{formatRules}", with: formatRules)
            .replacingOccurrences(of: "{allowedTags}", with: allowedTags)
    }
}

struct SavedPromptPreset: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var target: PromptTarget
    var body: String
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        target: PromptTarget,
        body: String,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.target = target
        self.body = body
        self.updatedAt = updatedAt
    }
}

/// Completed translation entry pushed down in the Home screen stacked feed when the user presses Return.
struct HomeSessionCard: Identifiable, Equatable, Sendable {
    let id: UUID
    let sourceLanguage: TranslationLanguage
    let targetLanguage: TranslationLanguage
    let sourceText: String
    let translatedText: String
    let pronunciation: String?
    let usageNote: String?
    let engineLabel: String?
    var isFavorite: Bool
    let recordID: UUID?
    let createdAt: Date

    init(
        id: UUID = UUID(),
        sourceLanguage: TranslationLanguage,
        targetLanguage: TranslationLanguage,
        sourceText: String,
        translatedText: String,
        pronunciation: String? = nil,
        usageNote: String? = nil,
        engineLabel: String? = nil,
        isFavorite: Bool = false,
        recordID: UUID? = nil,
        createdAt: Date = .now
    ) {
        self.id = id
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.pronunciation = pronunciation
        self.usageNote = usageNote
        self.engineLabel = engineLabel
        self.isFavorite = isFavorite
        self.recordID = recordID
        self.createdAt = createdAt
    }
}
