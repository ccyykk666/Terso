import Foundation
import NaturalLanguage

struct TranslationLanguage: Identifiable, Hashable, Codable, Sendable {
    let code: String
    let displayName: String
    let shortName: String
    let keyboardShortName: String
    let englishName: String
    let speechCode: String
    let isAutoDetect: Bool

    var id: String { code }

    func matchesSearch(_ query: String) -> Bool {
        let normalized = query.replacingOccurrences(of: "_", with: "-")
        let nativeName = locale?.localizedString(forIdentifier: code) ?? ""
        return [displayName, englishName, keyboardShortName, code, nativeName].contains {
            $0.localizedStandardContains(normalized)
        }
    }

    var locale: Locale? {
        guard !isAutoDetect else { return nil }
        return Locale(identifier: code)
    }

    var localeLanguage: Locale.Language? {
        guard !isAutoDetect else { return nil }
        return Locale.Language(identifier: code)
    }

    var keyboardBadgeText: String {
        "\(keyboardShortName)键盘"
    }

    var supportsPronunciation: Bool {
        let prefixes = ["ja", "ko", "zh", "ar", "ru", "th", "hi"]
        return prefixes.contains { code.hasPrefix($0) }
    }

    /// Localized input placeholder matching copy-v3.md for both source and target boxes.
    var inputPlaceholder: String {
        switch code {
        case "zh-Hans": "输入文本"
        case "zh-Hant": "輸入文字"
        case "en-US": "Enter text"
        case "ja-JP": "テキストを入力"
        case "ko-KR": "텍스트 입력"
        case "vi-VN": "Nhập văn bản"
        case "fr-FR": "Saisir du texte"
        case "de-DE": "Text eingeben"
        case "es-ES": "Introducir texto"
        case "it-IT": "Inserisci testo"
        case "pt-BR": "Digite o texto"
        case "ru-RU": "Введите текст"
        case "ar-SA": "أدخل النص"
        case "th-TH": "ป้อนข้อความ"
        case "id-ID": "Masukkan teks"
        default: "输入文本"
        }
    }

    /// Default currency code associated with this language for menu price conversion.
    var defaultCurrencyCode: String {
        switch code {
        case "zh-Hans": "CNY"
        case "zh-Hant": "TWD"
        case "en-US": "USD"
        case "ja-JP": "JPY"
        case "ko-KR": "KRW"
        case "fr-FR", "de-DE", "es-ES", "it-IT": "EUR"
        case "th-TH": "THB"
        case "vi-VN": "VND"
        case "id-ID": "IDR"
        case "pt-BR": "BRL"
        case "ru-RU": "RUB"
        case "ar-SA": "SAR"
        case "tr-TR": "TRY"
        case "hi-IN": "INR"
        default: "USD"
        }
    }

    /// Polite opening sentence shown at the top of the full-screen staff order card.
    var staffOrderOpeningPhrase: String? {
        switch code {
        case "ja-JP": "こちらをお願いします"
        case "en-US": "I'd like to order:"
        case "ko-KR": "이것들로 주문할게요"
        case "th-TH": "ขอสั่งตามนี้ครับ/ค่ะ"
        case "fr-FR": "Je voudrais commander :"
        case "de-DE": "Ich möchte gern bestellen:"
        case "es-ES": "Quisiera pedir:"
        case "it-IT": "Vorrei ordinare:"
        case "vi-VN": "Tôi muốn gọi món này:"
        case "zh-Hans", "zh-Hant": "请给我点这些："
        default: nil
        }
    }

    static let autoDetect = TranslationLanguage(
        code: "auto",
        displayName: "自动检测",
        shortName: "自动检测",
        keyboardShortName: "",
        englishName: "Auto Detect",
        speechCode: "zh-CN",
        isAutoDetect: true
    )

    static let chineseSimplified = TranslationLanguage(
        code: "zh-Hans",
        displayName: "中文（简体）",
        shortName: "中文",
        keyboardShortName: "中文",
        englishName: "Simplified Chinese",
        speechCode: "zh-CN",
        isAutoDetect: false
    )

    static let chineseTraditional = TranslationLanguage(
        code: "zh-Hant",
        displayName: "中文（繁体）",
        shortName: "繁体中文",
        keyboardShortName: "繁体中文",
        englishName: "Traditional Chinese",
        speechCode: "zh-TW",
        isAutoDetect: false
    )

    static let english = TranslationLanguage(
        code: "en-US",
        displayName: "英语",
        shortName: "英语",
        keyboardShortName: "英文",
        englishName: "English",
        speechCode: "en-US",
        isAutoDetect: false
    )

    static let japanese = TranslationLanguage(
        code: "ja-JP",
        displayName: "日语",
        shortName: "日语",
        keyboardShortName: "日语",
        englishName: "Japanese",
        speechCode: "ja-JP",
        isAutoDetect: false
    )

    static let korean = TranslationLanguage(
        code: "ko-KR",
        displayName: "韩语",
        shortName: "韩语",
        keyboardShortName: "韩语",
        englishName: "Korean",
        speechCode: "ko-KR",
        isAutoDetect: false
    )

    static let french = TranslationLanguage(
        code: "fr-FR",
        displayName: "法语",
        shortName: "法语",
        keyboardShortName: "法语",
        englishName: "French",
        speechCode: "fr-FR",
        isAutoDetect: false
    )

    static let german = TranslationLanguage(
        code: "de-DE",
        displayName: "德语",
        shortName: "德语",
        keyboardShortName: "德语",
        englishName: "German",
        speechCode: "de-DE",
        isAutoDetect: false
    )

    static let spanish = TranslationLanguage(
        code: "es-ES",
        displayName: "西班牙语",
        shortName: "西班牙语",
        keyboardShortName: "西班牙语",
        englishName: "Spanish",
        speechCode: "es-ES",
        isAutoDetect: false
    )

    static let arabic = TranslationLanguage(
        code: "ar-SA",
        displayName: "阿拉伯语",
        shortName: "阿拉伯语",
        keyboardShortName: "阿拉伯语",
        englishName: "Arabic",
        speechCode: "ar-SA",
        isAutoDetect: false
    )

    static let russian = TranslationLanguage(
        code: "ru-RU",
        displayName: "俄语",
        shortName: "俄语",
        keyboardShortName: "俄语",
        englishName: "Russian",
        speechCode: "ru-RU",
        isAutoDetect: false
    )

    static let italian = TranslationLanguage(
        code: "it-IT",
        displayName: "意大利语",
        shortName: "意大利语",
        keyboardShortName: "意大利语",
        englishName: "Italian",
        speechCode: "it-IT",
        isAutoDetect: false
    )

    static let portuguese = TranslationLanguage(
        code: "pt-BR",
        displayName: "葡萄牙语",
        shortName: "葡萄牙语",
        keyboardShortName: "葡萄牙语",
        englishName: "Portuguese",
        speechCode: "pt-BR",
        isAutoDetect: false
    )

    static let thai = TranslationLanguage(
        code: "th-TH",
        displayName: "泰语",
        shortName: "泰语",
        keyboardShortName: "泰语",
        englishName: "Thai",
        speechCode: "th-TH",
        isAutoDetect: false
    )

    static let vietnamese = TranslationLanguage(
        code: "vi-VN",
        displayName: "越南语",
        shortName: "越南语",
        keyboardShortName: "越南语",
        englishName: "Vietnamese",
        speechCode: "vi-VN",
        isAutoDetect: false
    )

    static let indonesian = TranslationLanguage(
        code: "id-ID",
        displayName: "印尼语",
        shortName: "印尼语",
        keyboardShortName: "印尼语",
        englishName: "Indonesian",
        speechCode: "id-ID",
        isAutoDetect: false
    )

    static let turkish = TranslationLanguage(
        code: "tr-TR",
        displayName: "土耳其语",
        shortName: "土耳其语",
        keyboardShortName: "土耳其语",
        englishName: "Turkish",
        speechCode: "tr-TR",
        isAutoDetect: false
    )

    static let hindi = TranslationLanguage(
        code: "hi-IN",
        displayName: "印地语",
        shortName: "印地语",
        keyboardShortName: "印地语",
        englishName: "Hindi",
        speechCode: "hi-IN",
        isAutoDetect: false
    )

    static let concreteLanguages: [TranslationLanguage] = [
        .chineseSimplified,
        .english,
        .japanese,
        .korean,
        .arabic,
        .french,
        .german,
        .spanish,
        .russian,
        .chineseTraditional,
        .italian,
        .portuguese,
        .thai,
        .vietnamese,
        .indonesian,
        .turkish,
        .hindi,
    ]

    static let sourceLanguages: [TranslationLanguage] = [.autoDetect] + concreteLanguages

    static func language(forCode code: String) -> TranslationLanguage {
        if code == "auto" { return .autoDetect }
        if let exact = concreteLanguages.first(where: { $0.code.caseInsensitiveCompare(code) == .orderedSame }) {
            return exact
        }
        let lower = code.lowercased()
        if lower.hasPrefix("zh-hant") || lower.hasPrefix("zh-tw") || lower.hasPrefix("zh-hk") {
            return .chineseTraditional
        }
        if lower.hasPrefix("zh") { return .chineseSimplified }
        if lower.hasPrefix("en") { return .english }
        if lower.hasPrefix("ja") { return .japanese }
        if lower.hasPrefix("ko") { return .korean }
        if lower.hasPrefix("fr") { return .french }
        if lower.hasPrefix("de") { return .german }
        if lower.hasPrefix("es") { return .spanish }
        if lower.hasPrefix("ar") { return .arabic }
        if lower.hasPrefix("ru") { return .russian }
        if lower.hasPrefix("it") { return .italian }
        if lower.hasPrefix("pt") { return .portuguese }
        if lower.hasPrefix("th") { return .thai }
        if lower.hasPrefix("vi") { return .vietnamese }
        if lower.hasPrefix("id") { return .indonesian }
        if lower.hasPrefix("tr") { return .turkish }
        if lower.hasPrefix("hi") { return .hindi }
        return .english
    }

    static func detect(in text: String) -> TranslationLanguage? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        guard let dominant = recognizer.dominantLanguage else { return nil }
        switch dominant {
        case .simplifiedChinese: return .chineseSimplified
        case .traditionalChinese: return .chineseTraditional
        case .english: return .english
        case .japanese: return .japanese
        case .korean: return .korean
        case .french: return .french
        case .german: return .german
        case .spanish: return .spanish
        case .arabic: return .arabic
        case .russian: return .russian
        case .italian: return .italian
        case .portuguese: return .portuguese
        case .thai: return .thai
        case .vietnamese: return .vietnamese
        case .indonesian: return .indonesian
        case .turkish: return .turkish
        case .hindi: return .hindi
        default: return nil
        }
    }
}
