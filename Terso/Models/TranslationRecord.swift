import Foundation
import SwiftData

@Model
final class TranslationRecord {
    var id: UUID
    var sourceText: String
    var translatedText: String
    var pronunciation: String?
    var usageNote: String?
    var sourceLanguageCode: String
    var targetLanguageCode: String
    var engineRaw: String
    var engineDetail: String?
    var toneRaw: String
    var isFavorite: Bool
    var createdAt: Date

    init(
        id: UUID = UUID(),
        sourceText: String,
        translatedText: String,
        pronunciation: String? = nil,
        usageNote: String? = nil,
        sourceLanguageCode: String,
        targetLanguageCode: String,
        engine: TranslationEngine,
        engineDetail: String? = nil,
        tone: TranslationTone = .natural,
        isFavorite: Bool = false,
        createdAt: Date = .now
    ) {
        self.id = id
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.pronunciation = pronunciation
        self.usageNote = usageNote
        self.sourceLanguageCode = sourceLanguageCode
        self.targetLanguageCode = targetLanguageCode
        self.engineRaw = engine.rawValue
        self.engineDetail = engineDetail
        self.toneRaw = tone.rawValue
        self.isFavorite = isFavorite
        self.createdAt = createdAt
    }

    var engine: TranslationEngine {
        TranslationEngine(rawValue: engineRaw) ?? .systemTranslation
    }

    var tone: TranslationTone {
        TranslationTone(rawValue: toneRaw) ?? .natural
    }

    var sourceLanguage: TranslationLanguage {
        TranslationLanguage.language(forCode: sourceLanguageCode)
    }

    var targetLanguage: TranslationLanguage {
        TranslationLanguage.language(forCode: targetLanguageCode)
    }

    /// Canonical unordered language pair key for single-row filter chips (e.g. "中文 ⇄ 日语").
    var normalizedPairLabel: String {
        let a = sourceLanguage.shortName
        let b = targetLanguage.shortName
        if a <= b {
            return "\(a) ⇄ \(b)"
        }
        return "\(b) ⇄ \(a)"
    }
}
