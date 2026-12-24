import Foundation
import FoundationModels
import NaturalLanguage
import UIKit

enum MenuAnalysisFailure: LocalizedError, Equatable, Sendable {
    case missingAICredential
    case visionUnsupported
    case requestFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingAICredential: "菜单识图需登录 ChatGPT / OpenRouter 或配置云端识图模型"
        case .visionUnsupported: "当前模型不支持识图"
        case .requestFailed(let detail): detail.isEmpty ? "菜单解析失败" : detail
        }
    }
}

extension UIImage {
    /// Produces an upright `.up` image scaled down to `maxDimension` so AI bounding boxes
    /// and displayed pixels share an identical coordinate space.
    nonisolated func tersoNormalizedUpright(maxDimension: CGFloat = 1600) -> UIImage {
        let originalSize = size
        guard originalSize.width > 0, originalSize.height > 0 else { return self }
        let longest = max(originalSize.width, originalSize.height)
        let ratio = longest > maxDimension ? (maxDimension / longest) : 1.0
        let targetSize = CGSize(
            width: max(1, (originalSize.width * ratio).rounded()),
            height: max(1, (originalSize.height * ratio).rounded())
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { _ in
            self.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }
}

/// Pure, unit-tested JSON parser and post-processor for structured menu vision responses.
nonisolated enum MenuAnalysisParser {
    static func parse(
        rawText: String,
        engineLabel: String,
        targetLanguage: TranslationLanguage = .chineseSimplified
    ) -> MenuAnalysisResult? {
        guard let jsonString = extractJSONObject(from: rawText),
              let data = jsonString.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        let hasNestedSections = ((root["sections"] as? [[String: Any]])?.isEmpty == false)
            || ((root["categories"] as? [[String: Any]])?.isEmpty == false)
        let isMenu = (root["isMenu"] as? Bool)
            ?? ((root["dishes"] as? [[String: Any]])?.isEmpty == false || hasNestedSections)
        let detectedLang = (root["detectedLanguageCode"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rootCurrency = CurrencyInfo.normalizeCode(root["detectedCurrencyCode"] as? String)

        if !isMenu {
            let paragraphs = (root["fallbackParagraphs"] as? [String] ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return MenuAnalysisResult(
                isMenu: false,
                detectedLanguageCode: detectedLang,
                detectedCurrencyCode: nil,
                dishes: [],
                fallbackParagraphs: paragraphs,
                engineLabel: engineLabel
            )
        }

        // Flatten either top-level `dishes` or nested `sections` / `categories` arrays.
        var rawPairs: [(entry: [String: Any], inheritedCategory: String?)] = []
        if let rawDishes = root["dishes"] as? [[String: Any]], !rawDishes.isEmpty {
            rawPairs = rawDishes.map { ($0, nil) }
        } else if let rawSections = (root["sections"] as? [[String: Any]]) ?? (root["categories"] as? [[String: Any]]) {
            for section in rawSections {
                let sectionTitle = (section["category"] as? String)
                    ?? (section["title"] as? String)
                    ?? (section["name"] as? String)
                    ?? (section["section"] as? String)
                let items = (section["dishes"] as? [[String: Any]])
                    ?? (section["items"] as? [[String: Any]])
                    ?? []
                for item in items {
                    rawPairs.append((item, sectionTitle))
                }
            }
        }

        var dishes: [MenuDishItem] = []

        for (entry, inheritedCategory) in rawPairs {
            let translated = sanitizeDishName(entry["translatedName"] as? String ?? "")
            let original = sanitizeDishName(entry["originalName"] as? String ?? "")
            guard !translated.isEmpty || !original.isEmpty else { continue }
            if isLikelyNonDishHeaderOrMetadata(original) || isLikelyNonDishHeaderOrMetadata(translated) {
                continue
            }

            let rawCategory = (entry["category"] as? String)
                ?? (entry["section"] as? String)
                ?? (entry["group"] as? String)
                ?? inheritedCategory
            let category = canonicalizeCategory(rawCategory, targetLanguage: targetLanguage)

            let summary = (entry["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawTags = entry["tags"] as? [String] ?? []
            var cleanTags: [String] = []
            for tag in rawTags {
                let t = tag.trimmingCharacters(in: .whitespacesAndNewlines)
                if MenuDishItem.allowedTags.contains(t), !cleanTags.contains(t) {
                    cleanTags.append(t)
                    if cleanTags.count == 3 { break }
                }
            }

            // Strictly require price > 0 so unpriced items NEVER display "₫0 / ≈ ¥0".
            let price: Double?
            if let num = entry["originalPrice"] as? NSNumber {
                price = num.doubleValue > 0 ? num.doubleValue : nil
            } else if let str = entry["originalPrice"] as? String {
                let cleaned = str.replacingOccurrences(of: ",", with: "")
                    .filter { $0.isNumber || $0 == "." }
                if let parsed = Double(cleaned), parsed > 0 {
                    price = parsed
                } else {
                    price = nil
                }
            } else {
                price = nil
            }

            let currency = CurrencyInfo.normalizeCode(entry["originalCurrency"] as? String) ?? rootCurrency
            let dishBox = parseBox(entry["dishImageBox"])
            let textBox = parseBox(entry["textBox"])

            dishes.append(MenuDishItem(
                translatedName: translated.isEmpty ? original : translated,
                originalName: original.isEmpty ? translated : original,
                category: category,
                summary: (summary?.isEmpty == false) ? summary : nil,
                tags: cleanTags,
                originalPrice: price,
                originalCurrency: currency,
                dishImageBox: dishBox,
                textBox: textBox
            ))
        }

        let fallbackParagraphs = (root["fallbackParagraphs"] as? [String] ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        if dishes.isEmpty {
            return MenuAnalysisResult(
                isMenu: false,
                detectedLanguageCode: detectedLang,
                detectedCurrencyCode: nil,
                dishes: [],
                fallbackParagraphs: fallbackParagraphs,
                engineLabel: engineLabel
            )
        }

        let resolvedCurrency = rootCurrency ?? dishes.compactMap(\.originalCurrency).first
        return MenuAnalysisResult(
            isMenu: true,
            detectedLanguageCode: detectedLang,
            detectedCurrencyCode: resolvedCurrency,
            dishes: dishes,
            fallbackParagraphs: [],
            engineLabel: engineLabel
        )
    }

    /// Post-processes parsed menu dishes against verified OCR geometry:
    /// 1. Removes top-of-menu restaurant signs / brand logos located above `MENU` / first section header
    ///    that have no printed same-row price in OCR (even if the AI mistakenly assigned a shared price).
    /// 2. Backfills missing dish categories from recognized OCR section headers in the same column.
    static func postProcess(
        _ result: MenuAnalysisResult,
        ocrHints: [CameraTextBlock],
        targetLanguage: TranslationLanguage = .chineseSimplified
    ) -> MenuAnalysisResult {
        guard result.isMenu, !result.dishes.isEmpty, !ocrHints.isEmpty else {
            return result
        }

        let priceBlocks = ocrHints.filter { isLikelyPriceLine($0.sourceText) }

        // 1. Identify top-of-menu header anchor (e.g. "MENU" / "THỰC ĐƠN" or top section header like "MÓN CHÍNH").
        let menuTitleAnchorY = ocrHints
            .filter { isLikelyMenuTitle($0.sourceText) && $0.normalizedRect.minY < 0.45 }
            .map { Double($0.normalizedRect.minY) }
            .min()

        let sectionHeaders: [(title: String, rect: CGRect)] = ocrHints.compactMap { block in
            guard let title = recognizedCategoryTitle(from: block.sourceText, targetLanguage: targetLanguage) else {
                return nil
            }
            return (title: title, rect: block.normalizedRect)
        }

        let candidateSectionAnchorY = sectionHeaders
            .filter { $0.rect.minY < 0.38 }
            .map { Double($0.rect.minY) }
            .min()

        // Pre-locate each dish against OCR (or AI textBox) for anchor checking.
        let initialBoxes: [NormalizedBox?] = result.dishes.map { dish in
            MenuDishLocator.locateOCRMatch(for: dish, in: ocrHints, minScore: 0.45)?.box ?? dish.textBox
        }

        var topAnchorY: Double? = menuTitleAnchorY
        if let secY = candidateSectionAnchorY {
            // Only treat a top section header as a restaurant-name cutoff when at most 2 candidate dishes sit above it.
            let countAboveSection = initialBoxes.compactMap { $0 }.filter { ($0.y + $0.h * 0.5) < secY }.count
            if countAboveSection <= 2 {
                topAnchorY = max(topAnchorY ?? secY, secY)
            }
        }

        var filteredDishes: [MenuDishItem] = []
        for (idx, dish) in result.dishes.enumerated() {
            if let anchorY = topAnchorY,
               let box = initialBoxes[idx],
               (box.y + box.h * 0.5) < anchorY {
                let dishMidY = box.y + box.h * 0.5
                let rowTolerance = max(0.024, box.h * 0.90)
                let hasSameRowOCRPrice = priceBlocks.contains { price in
                    abs(Double(price.normalizedRect.midY) - dishMidY) <= rowTolerance
                        && Double(price.normalizedRect.minX) >= box.x
                }
                if !hasSameRowOCRPrice {
                    continue
                }
            }
            filteredDishes.append(dish)
        }

        // Never wipe every dish if an unusual layout triggered the heuristic on everything.
        if filteredDishes.isEmpty {
            filteredDishes = result.dishes
        }

        // 2. OCR category backfill for any dish missing `category` when recognized section headers exist.
        if !sectionHeaders.isEmpty {
            let hasLeftHeader = sectionHeaders.contains { $0.rect.midX < 0.50 }
            let hasRightHeader = sectionHeaders.contains { $0.rect.midX >= 0.50 }
            let twoColumnHeaders = hasLeftHeader && hasRightHeader

            for idx in filteredDishes.indices {
                let dish = filteredDishes[idx]
                if let existing = canonicalizeCategory(dish.category, targetLanguage: targetLanguage) {
                    if existing != dish.category {
                        filteredDishes[idx] = MenuDishItem(
                            id: dish.id,
                            translatedName: dish.translatedName,
                            originalName: dish.originalName,
                            category: existing,
                            summary: dish.summary,
                            tags: dish.tags,
                            originalPrice: dish.originalPrice,
                            originalCurrency: dish.originalCurrency,
                            dishImageBox: dish.dishImageBox,
                            textBox: dish.textBox
                        )
                    }
                    continue
                }

                guard let box = MenuDishLocator.locateBox(
                    for: dish,
                    at: idx,
                    in: filteredDishes,
                    ocrBlocks: ocrHints
                ) else { continue }

                let dishMidX = box.x + box.w * 0.5
                let dishMidY = box.y + box.h * 0.5
                let dishInLeft = dishMidX < 0.50

                let candidates = sectionHeaders.filter { header in
                    guard Double(header.rect.minY) < dishMidY else { return false }
                    if twoColumnHeaders {
                        let headerIsFullWidth = header.rect.width >= 0.42
                        let headerInLeft = header.rect.midX < 0.50
                        return headerIsFullWidth || (headerInLeft == dishInLeft)
                    }
                    return true
                }

                if let matchedHeader = candidates.max(by: { lhs, rhs in
                    if abs(lhs.rect.midY - rhs.rect.midY) > 0.02 {
                        return lhs.rect.midY < rhs.rect.midY
                    }
                    return abs(Double(lhs.rect.midX) - dishMidX) > abs(Double(rhs.rect.midX) - dishMidX)
                }) {
                    filteredDishes[idx] = MenuDishItem(
                        id: dish.id,
                        translatedName: dish.translatedName,
                        originalName: dish.originalName,
                        category: matchedHeader.title,
                        summary: dish.summary,
                        tags: dish.tags,
                        originalPrice: dish.originalPrice,
                        originalCurrency: dish.originalCurrency,
                        dishImageBox: dish.dishImageBox,
                        textBox: dish.textBox
                    )
                }
            }
        }

        return MenuAnalysisResult(
            isMenu: result.isMenu,
            detectedLanguageCode: result.detectedLanguageCode,
            detectedCurrencyCode: result.detectedCurrencyCode,
            dishes: filteredDishes,
            fallbackParagraphs: result.fallbackParagraphs,
            engineLabel: result.engineLabel,
            isDebugFixture: result.isDebugFixture
        )
    }

    static func parseBox(_ raw: Any?) -> NormalizedBox? {
        if let arr = raw as? [NSNumber], arr.count == 4 {
            let box = NormalizedBox(
                x: arr[0].doubleValue,
                y: arr[1].doubleValue,
                w: arr[2].doubleValue,
                h: arr[3].doubleValue
            )
            return box.isValid ? box : nil
        }
        if let dict = raw as? [String: NSNumber],
           let x = dict["x"]?.doubleValue,
           let y = dict["y"]?.doubleValue,
           let w = dict["w"]?.doubleValue,
           let h = dict["h"]?.doubleValue {
            let box = NormalizedBox(x: x, y: y, w: w, h: h)
            return box.isValid ? box : nil
        }
        return nil
    }

    static func extractJSONObject(from text: String) -> String? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("```") {
            let lines = trimmed.components(separatedBy: .newlines)
            let stripped = lines.dropFirst().dropLast(lines.last?.trimmingCharacters(in: .whitespaces).hasPrefix("```") == true ? 1 : 0)
            trimmed = stripped.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let start = trimmed.firstIndex(of: "{"),
              let end = trimmed.lastIndex(of: "}")
        else { return nil }
        return String(trimmed[start...end])
    }

    /// Strips accidentally echoed separators (`| 45.000VND`) or trailing standalone prices from dish names.
    static func sanitizeDishName(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let pipe = cleaned.firstIndex(of: "|") {
            let left = String(cleaned[..<pipe]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !left.isEmpty {
                cleaned = left
            }
        }
        cleaned = cleaned.replacingOccurrences(
            of: #"(?i)\s*[0-9]+(?:[.,][0-9]+)?(?:\s*[-–~]\s*[0-9]+(?:[.,][0-9]+)?)?\s*(vnd|usd|eur|jpy|krw|cny|rmb|thb|hkd|twd|sgd|gbp|aud|cad|đ)\s*$"#,
            with: "",
            options: .regularExpression
        )
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Normalizes a printed/parsed heading into folded ASCII/lowercase text (handling Vietnamese Đ/đ).
    private static func foldedHeadingKey(_ raw: String) -> String {
        let preFolded = raw
            .replacingOccurrences(of: "Đ", with: "D")
            .replacingOccurrences(of: "đ", with: "d")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let folded = preFolded.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US"))
        let stripped = folded.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.symbols).union(.whitespacesAndNewlines))
        return stripped
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .lowercased()
    }

    static func isLikelyMenuTitle(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let key = foldedHeadingKey(trimmed)
        let menuTitles: Set<String> = [
            "menu", "thuc don", "菜单", "菜單", "メニュー", "お品書き", "메뉴", "메뉴판", "food menu", "drink menu",
        ]
        return menuTitles.contains(key) || menuTitles.contains(trimmed.lowercased())
    }

    /// Recognizes printed menu section/category headers (e.g. `MÓN CHÍNH`, `MÓN THÊM`, `THỨC UỐNG`, `MAINS`, `SIDES`, `DRINKS`)
    /// and maps them into the requested target language.
    static func recognizedCategoryTitle(
        from raw: String,
        targetLanguage: TranslationLanguage = .chineseSimplified
    ) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 36 else { return nil }
        let key = foldedHeadingKey(trimmed)
        let isChineseTarget = targetLanguage.code.lowercased().hasPrefix("zh")

        func label(zh: String, en: String) -> String {
            isChineseTarget ? zh : en
        }

        switch key {
        case "mon chinh", "mains", "main course", "main courses", "main dish", "main dishes", "entrees", "entree", "主菜", "主食", "メイン", "メインディッシュ", "메인", "식사":
            return label(zh: "主菜", en: "Mains")
        case "mon them", "mon phu", "goi them", "sides", "side dish", "side dishes", "配菜", "副菜", "サイド", "サイドメニュー", "사이드":
            return label(zh: "配菜", en: "Sides")
        case "extras", "extra", "add-ons", "add ons", "addons", "toppings", "topping", "加料", "加点", "配料", "トッピング", "추가":
            return label(zh: "加料", en: "Add-ons")
        case "thuc uong", "do uong", "nuoc uong", "nuoc giai khat", "giai khat", "drinks", "drink", "beverages", "beverage", "饮品", "饮料", "酒水", "茶饮", "ドリンク", "お飲み物", "음료", "주류":
            return label(zh: "饮品", en: "Drinks")
        case "trang mieng", "desserts", "dessert", "sweets", "sweet", "甜品", "甜点", "デザート", "디저트":
            return label(zh: "甜品", en: "Desserts")
        case "khai vi", "appetizers", "appetizer", "starters", "starter", "前菜", "开胃菜", "冷菜", "涼菜", "凉菜", "前菜・おつまみ", "おつまみ", "에피타이저":
            return label(zh: "前菜", en: "Appetizers")
        case "an vat", "mon nhe", "snacks", "snack", "small plates", "tapas", "小吃", "点心", "小食", "一品料理":
            return label(zh: "小吃", en: "Snacks")
        case "soups", "soup", "canh", "汤类", "汤品", "汤", "スープ":
            return label(zh: "汤类", en: "Soups")
        case "salads", "salad", "goi", "nom", "沙拉", "サラダ":
            return label(zh: "沙拉", en: "Salads")
        case "specials", "special", "signature", "house specials", "dac biet", "mon dac biet", "招牌", "特色", "推荐", "おすすめ":
            return label(zh: "招牌", en: "Specials")
        case "combo", "combos", "set menu", "sets", "套餐", "セット", "세트":
            return label(zh: "套餐", en: "Sets")
        default:
            return nil
        }
    }

    static func canonicalizeCategory(
        _ raw: String?,
        targetLanguage: TranslationLanguage = .chineseSimplified
    ) -> String? {
        guard let raw else { return nil }
        let cleaned = raw
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":：-—•·[]()（）")))
        guard !cleaned.isEmpty else { return nil }
        let key = foldedHeadingKey(cleaned)
        if key.isEmpty || key == "null" || key == "none" || key == "n/a" || key == "nil" || isLikelyMenuTitle(cleaned) {
            return nil
        }
        if let mapped = recognizedCategoryTitle(from: cleaned, targetLanguage: targetLanguage) {
            return mapped
        }
        return cleaned
    }

    static func isLikelyMetadataOrMenuTitle(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let lower = trimmed.lowercased()
        let key = foldedHeadingKey(trimmed)

        if isLikelyMenuTitle(trimmed) {
            return true
        }
        if lower.contains("since 19") || lower.contains("since 20")
            || lower.hasPrefix("đc:") || lower.hasPrefix("dc:") || lower.hasPrefix("địa chỉ") || lower.hasPrefix("dia chi")
            || lower.hasPrefix("đt:") || lower.hasPrefix("dt:") || lower.hasPrefix("tel:") || lower.hasPrefix("hotline")
            || lower.contains("facebook.com") || lower.contains("instagram") || lower.contains("www.")
            || key == "food" {
            return true
        }
        return false
    }

    /// Rejects restaurant slogans, years ("SINCE 1984"), addresses/phones, menu titles, and section headings
    /// so none of them can ever appear as orderable dishes.
    static func isLikelyNonDishHeaderOrMetadata(_ raw: String) -> Bool {
        if isLikelyMetadataOrMenuTitle(raw) {
            return true
        }
        return recognizedCategoryTitle(from: raw) != nil
    }

    static func isLikelyPriceLine(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 26 else { return false }
        let digitCount = trimmed.filter(\.isNumber).count
        guard digitCount >= 1 else { return false }
        let stripped = trimmed
            .replacingOccurrences(
                of: #"(?i)\b(vnd|usd|eur|jpy|krw|cny|rmb|hkd|twd|sgd|thb|gbp|aud|cad|myr|idr|php|ntd|k|đ|d)\b"#,
                with: "",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"(?i)[0-9.,\s\-–~+/:]+(vnd|usd|eur|jpy|krw|cny|rmb|hkd|twd|sgd|thb|gbp|aud|cad|myr|idr|php|ntd|k|đ|d)"#,
                with: "",
                options: .regularExpression
            )
        let remainingLetters = stripped.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        return remainingLetters.isEmpty
    }
}

nonisolated struct MenuAnalysisService: Sendable {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func analyze(
        image: UIImage,
        targetLanguage: TranslationLanguage,
        customPrompt: String? = nil,
        ocrHints: [CameraTextBlock] = [],
        credentials: [ResolvedAICredential],
        engineOrder: [TranslationEngine] = [.customModel, .appleIntelligence, .systemTranslation],
        debugFixtureEnabled: Bool
    ) async throws -> MenuAnalysisResult {
        #if DEBUG
        if debugFixtureEnabled {
            try? await Task.sleep(for: .milliseconds(550))
            return Self.debugFixtureMenu()
        }
        #endif

        let normalized = image.tersoNormalizedUpright(maxDimension: 1200)
        let basePrompt = Self.buildMenuPrompt(targetLanguage: targetLanguage, ocrHints: ocrHints)
        let prompt: String
        if let custom = customPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            if custom.contains("\"isMenu\"") {
                prompt = custom
            } else {
                prompt = """
                \(basePrompt)
                Additional instructions from the user (must still strictly follow the JSON schema above):
                \(custom)
                """
            }
        } else {
            prompt = basePrompt
        }

        // Always try Cloud Vision first whenever any Cloud AI credential is configured
        // because vision models read layout, shared-price brackets, and small-language dishes far more accurately than on-device 3B.
        enum MenuEngineStage {
            case cloudAI
            case appleIntelligence
        }
        var stages: [MenuEngineStage] = []
        if !credentials.isEmpty {
            stages.append(.cloudAI)
        }
        stages.append(.appleIntelligence)

        var lastFailure: MenuAnalysisFailure?

        for stage in stages {
            try Task.checkCancellation()
            switch stage {
            case .cloudAI:
                guard !credentials.isEmpty else { continue }
                guard let jpegData = normalized.jpegData(compressionQuality: 0.68) else {
                    lastFailure = .requestFailed("图片处理失败")
                    continue
                }
                for credential in credentials {
                    try Task.checkCancellation()
                    do {
                        let rawText = try await callCloudVision(
                            jpegData: jpegData,
                            prompt: prompt,
                            credential: credential
                        )
                        if let parsed = MenuAnalysisParser.parse(
                            rawText: rawText,
                            engineLabel: credential.badgeLabel,
                            targetLanguage: targetLanguage
                        ) {
                            return MenuAnalysisParser.postProcess(
                                parsed,
                                ocrHints: ocrHints,
                                targetLanguage: targetLanguage
                            )
                        }
                        lastFailure = .requestFailed("\(credential.badgeLabel) 返回格式不兼容")
                    } catch let failure as MenuAnalysisFailure {
                        lastFailure = failure
                    } catch {
                        lastFailure = .requestFailed(error.localizedDescription)
                    }
                }

            case .appleIntelligence:
                guard !ocrHints.isEmpty else { continue }
                if let onDeviceResult = try await analyzeWithOnDeviceAppleIntelligence(
                    ocrHints: ocrHints,
                    targetLanguage: targetLanguage
                ) {
                    return onDeviceResult
                }
            }
        }

        if let lastFailure {
            throw lastFailure
        }
        throw credentials.isEmpty ? MenuAnalysisFailure.missingAICredential : MenuAnalysisFailure.requestFailed("菜单解析失败")
    }

    /// Safe on-device Apple Intelligence fallback using ONLY `SystemLanguageModel.default`
    /// grounded strictly on verified Vision OCR lines (never instantiates PCC and never invents dishes).
    private func analyzeWithOnDeviceAppleIntelligence(
        ocrHints: [CameraTextBlock],
        targetLanguage: TranslationLanguage
    ) async throws -> MenuAnalysisResult? {
        let model = SystemLanguageModel.default
        guard case .available = model.availability else { return nil }

        let compactLines = Self.buildCompactOCRMenuLines(from: ocrHints)
        guard !compactLines.isEmpty else { return nil }

        let instructions = """
        You are a strict menu organizer. Convert ONLY the provided OCR menu entries into a single valid JSON object.
        Never invent dishes or prices not present in the list.
        Every dish's `translatedName` MUST be written in \(targetLanguage.displayName) (\(targetLanguage.englishName)) — NEVER copy untranslated English or local-language text into `translatedName`.
        If a dish entry already provides a `translated:` hint in \(targetLanguage.displayName), use or refine that translation directly.
        If two lines describe the same dish in two languages (e.g. English + Vietnamese), output ONLY ONE merged dish entry, never two duplicates.
        Output ONLY raw JSON, no markdown fences, no commentary.
        """

        let prompt = """
        Menu OCR entries from a photo (already grouped by dish, section markers, and same-row price):
        \(compactLines)

        Return ONLY valid JSON matching:
        {"isMenu":true,"detectedLanguageCode":"vi-VN","detectedCurrencyCode":"VND","dishes":[{"category":"主菜","translatedName":"\(targetLanguage.displayName)菜名","originalName":"exact printed dish name","originalPrice":40000,"originalCurrency":"VND"}],"fallbackParagraphs":[]}
        Rules:
        - Include ONLY real orderable food/drink items present above. Strictly SKIP restaurant names/signs/logos at the very top of the menu (above MENU / THỰC ĐƠN or the first section header, e.g. "Phở Bát Đàn"), slogans (e.g. "SINCE 1984"), addresses ("ĐC:"), phone numbers ("ĐT:"), and section headers (e.g. "MENU", "MÓN CHÍNH", "MÓN THÊM", "DRINKS"). Never assign a shared price to a restaurant name.
        - `category`: translate the menu's printed section header into \(targetLanguage.displayName) (e.g. `[SECTION: MÓN CHÍNH]` -> "主菜", `[SECTION: MÓN THÊM]` / `MÓN PHỤ` -> "配菜", `THỨC UỐNG` / `ĐỒ UỐNG` -> "饮品", `TRÁNG MIỆNG` -> "甜品", `APPETIZERS` -> "前菜", `MAINS` -> "主菜", `SIDES` / `EXTRAS` -> "配菜" or "加料", `DRINKS` -> "饮品"). Preserve original menu order. Use null only if the menu has no section headings.
        - `originalName` must be a single clean printed dish name (NO prices, NO separators).
        - `translatedName` MUST be accurate, authentic culinary \(targetLanguage.displayName) (\(targetLanguage.englishName)) (e.g. PHỞ TÁI = 生牛肉河粉, PHỞ NẠM = 牛腩河粉, PHỞ GẦU = 牛胸肉河粉, PHỞ GÂN = 牛筋河粉, PHỞ BÒ VIÊN = 牛肉丸河粉, PHỞ THẬP CẨM = 综合牛肉河粉, PHỞ TÁI BẮP = 生牛肉牛腱河粉, QUẨY = 油条, TRỨNG CHẦN = 溏心蛋). Use the `translated:` hint whenever present.
        - `originalPrice` must be > 0 (e.g. 40.000VND -> 40000 with "VND"; 50K on a Vietnamese menu -> 50000 with "VND"; range 50.000-60.000 -> 50000). Use null (NEVER 0) if no price is shown. If a group of dishes shares one bracketed price (e.g. 50K beside a vertical line), apply that price to every dish in the group.
        - Merge bilingual lines for the same dish into a single entry.
        - If these lines are clearly NOT a menu, set "isMenu":false, "dishes":[], and put translated paragraphs in "fallbackParagraphs".
        """

        do {
            let session = LanguageModelSession(model: model, instructions: instructions)
            var latest = ""
            let stream = session.streamResponse(to: prompt)
            for try await snapshot in stream {
                try Task.checkCancellation()
                latest = snapshot.content
            }
            guard let parsed = MenuAnalysisParser.parse(
                rawText: latest,
                engineLabel: "Apple 智能",
                targetLanguage: targetLanguage
            ) else {
                return nil
            }
            let processed = MenuAnalysisParser.postProcess(
                parsed,
                ocrHints: ocrHints,
                targetLanguage: targetLanguage
            )
            if processed.isMenu && processed.dishes.isEmpty {
                return nil
            }
            return processed
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    /// Groups OCR blocks into compact column-ordered dish entries while preserving `[SECTION: ...]` markers,
    /// filtering out metadata and unpriced top-of-menu restaurant signs, merging adjacent bilingual lines,
    /// pairing each group strictly with its own row's price, and including any already-computed translation.
    private static func buildCompactOCRMenuLines(from blocks: [CameraTextBlock]) -> String {
        let cleaned = blocks.filter { !$0.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !cleaned.isEmpty else { return "" }

        let priceBlocks = cleaned.filter { MenuAnalysisParser.isLikelyPriceLine($0.sourceText) }

        // Detect top header anchor ("MENU" / "THỰC ĐƠN") to drop unpriced shop signs above it.
        let topMenuTitleY = cleaned
            .filter { MenuAnalysisParser.isLikelyMenuTitle($0.sourceText) && $0.normalizedRect.minY < 0.45 }
            .map { $0.normalizedRect.minY }
            .min()

        let textBlocks = cleaned.filter { block in
            if MenuAnalysisParser.isLikelyPriceLine(block.sourceText) { return false }
            if MenuAnalysisParser.isLikelyMetadataOrMenuTitle(block.sourceText) { return false }
            if let anchorY = topMenuTitleY, block.normalizedRect.midY < anchorY {
                let hasRowPrice = priceBlocks.contains { price in
                    abs(price.normalizedRect.midY - block.normalizedRect.midY) < max(0.024, block.normalizedRect.height * 0.9)
                        && price.normalizedRect.minX >= block.normalizedRect.minX
                }
                if !hasRowPrice { return false }
            }
            return true
        }

        // Detect two-column menus: split blocks into left/right halves if both halves have >= 4 lines.
        let leftHalf = textBlocks.filter { $0.normalizedRect.midX < 0.48 }
        let rightHalf = textBlocks.filter { $0.normalizedRect.midX >= 0.48 }
        let columns: [[CameraTextBlock]]
        if leftHalf.count >= 4 && rightHalf.count >= 4 {
            columns = [
                leftHalf.sorted { $0.normalizedRect.midY < $1.normalizedRect.midY },
                rightHalf.sorted { $0.normalizedRect.midY < $1.normalizedRect.midY },
            ]
        } else {
            columns = [
                textBlocks.sorted {
                    if abs($0.normalizedRect.midY - $1.normalizedRect.midY) > 0.025 {
                        return $0.normalizedRect.midY < $1.normalizedRect.midY
                    }
                    return $0.normalizedRect.minX < $1.normalizedRect.minX
                },
            ]
        }

        enum CompactMenuEntry {
            case sectionHeader(String)
            case dish(
                primaryBlock: CameraTextBlock,
                secondaryBlock: CameraTextBlock?,
                priceText: String?
            )
        }

        var entries: [CompactMenuEntry] = []
        for (colIdx, colBlocks) in columns.enumerated() {
            let inLeftCol = columns.count == 2 && colIdx == 0
            var idx = 0
            while idx < colBlocks.count {
                let first = colBlocks[idx]
                let firstText = first.sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !firstText.isEmpty else {
                    idx += 1
                    continue
                }

                // Preserve recognized section headers as explicit markers instead of discarding them.
                if MenuAnalysisParser.recognizedCategoryTitle(from: firstText) != nil {
                    entries.append(.sectionHeader(firstText))
                    idx += 1
                    continue
                }

                // Check if the next block directly beneath is a bilingual companion line for the same dish
                // (tight vertical gap, aligned left edge, different detected language, not a section header, and no separate price on both).
                var second: CameraTextBlock?
                if idx + 1 < colBlocks.count {
                    let next = colBlocks[idx + 1]
                    let nextIsSection = MenuAnalysisParser.recognizedCategoryTitle(from: next.sourceText) != nil
                    let gapY = next.normalizedRect.minY - first.normalizedRect.maxY
                    let maxAllowedGap = max(first.normalizedRect.height, next.normalizedRect.height) * 0.95
                    let alignedX = abs(next.normalizedRect.minX - first.normalizedRect.minX) < 0.08
                    let langA = dominantLanguageCode(first.sourceText)
                    let langB = dominantLanguageCode(next.sourceText)
                    let differentLang = (langA != nil && langB != nil && langA != langB)
                    let priceA = matchPrice(for: first, inLeftColumn: inLeftCol, prices: priceBlocks)
                    let priceB = matchPrice(for: next, inLeftColumn: inLeftCol, prices: priceBlocks)
                    let bothHaveDistinctPrices = (priceA != nil && priceB != nil && priceA?.id != priceB?.id)

                    if !nextIsSection && gapY >= -0.008 && gapY <= max(0.018, maxAllowedGap) && alignedX && differentLang && !bothHaveDistinctPrices {
                        second = next
                        idx += 2
                    } else {
                        idx += 1
                    }
                } else {
                    idx += 1
                }

                let groupMinY = min(first.normalizedRect.minY, second?.normalizedRect.minY ?? first.normalizedRect.minY)
                let groupMaxY = max(first.normalizedRect.maxY, second?.normalizedRect.maxY ?? first.normalizedRect.maxY)
                let groupMidY = (groupMinY + groupMaxY) / 2

                let matchedPrice = priceBlocks
                    .filter { price in
                        let inBand = price.normalizedRect.midY >= groupMinY - 0.012 && price.normalizedRect.midY <= groupMaxY + 0.012
                        let toRight = price.normalizedRect.minX >= first.normalizedRect.minX
                        let sameColumnBand: Bool
                        if columns.count == 2 {
                            sameColumnBand = inLeftCol ? (price.normalizedRect.midX < 0.56) : (price.normalizedRect.midX >= 0.48)
                        } else {
                            sameColumnBand = true
                        }
                        return inBand && toRight && sameColumnBand
                    }
                    .min(by: { abs($0.normalizedRect.midY - groupMidY) < abs($1.normalizedRect.midY - groupMidY) })

                entries.append(.dish(
                    primaryBlock: first,
                    secondaryBlock: second,
                    priceText: matchedPrice?.sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
                ))
            }
        }

        var lines: [String] = []
        var totalChars = 0
        var dishCount = 0
        for entry in entries {
            let line: String
            switch entry {
            case .sectionHeader(let title):
                line = "[SECTION: \(title)]"
            case .dish(let primaryBlock, let secondaryBlock, let priceText):
                guard dishCount < 34 else { continue }
                let orig = MenuAnalysisParser.sanitizeDishName(primaryBlock.sourceText)
                guard !orig.isEmpty else { continue }
                var parts = ["dish: \(orig)"]

                let bestTranslation: String? = {
                    let firstTrans = primaryBlock.translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !firstTrans.isEmpty && firstTrans.caseInsensitiveCompare(primaryBlock.sourceText) != .orderedSame {
                        return firstTrans
                    }
                    if let sec = secondaryBlock {
                        let secTrans = sec.translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !secTrans.isEmpty && secTrans.caseInsensitiveCompare(sec.sourceText) != .orderedSame {
                            return secTrans
                        }
                    }
                    return nil
                }()
                if let bestTranslation {
                    parts.append("translated: \(bestTranslation)")
                }
                if let priceText, !priceText.isEmpty {
                    parts.append("price: \(priceText)")
                }
                line = "- " + parts.joined(separator: "; ")
                dishCount += 1
            }
            if totalChars + line.count > 1800 { break }
            lines.append(line)
            totalChars += line.count + 1
        }
        return lines.joined(separator: "\n")
    }

    private static func matchPrice(
        for block: CameraTextBlock,
        inLeftColumn: Bool,
        prices: [CameraTextBlock]
    ) -> CameraTextBlock? {
        prices
            .filter { price in
                let sameRow = abs(price.normalizedRect.midY - block.normalizedRect.midY) < 0.022
                let toRight = price.normalizedRect.minX >= block.normalizedRect.minX
                let sameCol = inLeftColumn ? (price.normalizedRect.midX < 0.56) : (price.normalizedRect.midX >= 0.48)
                return sameRow && toRight && sameCol
            }
            .min(by: { abs($0.normalizedRect.midY - block.normalizedRect.midY) < abs($1.normalizedRect.midY - block.normalizedRect.midY) })
    }

    private static func dominantLanguageCode(_ text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let lang = recognizer.dominantLanguage, lang != .undetermined else { return nil }
        return lang.rawValue
    }

    private func callCloudVision(
        jpegData: Data,
        prompt: String,
        credential: ResolvedAICredential
    ) async throws -> String {
        // Force fast low/zero reasoning for menu vision JSON extraction (2-3x faster response).
        let effortsToTry: [ReasoningEffort?] = [.none, .low, nil]

        var lastError: MenuAnalysisFailure = .requestFailed("菜单解析失败")
        for effort in effortsToTry {
            do {
                return try await performCloudVisionAttempt(
                    jpegData: jpegData,
                    prompt: prompt,
                    credential: credential,
                    effortOverride: effort
                )
            } catch VisionRetryEffort.unsupported(let detail) {
                lastError = .requestFailed(detail)
                continue
            }
        }
        throw lastError
    }

    private enum VisionRetryEffort: Error {
        case unsupported(String)
    }

    private func performCloudVisionAttempt(
        jpegData: Data,
        prompt: String,
        credential: ResolvedAICredential,
        effortOverride: ReasoningEffort?
    ) async throws -> String {
        let base64 = jpegData.base64EncodedString()
        let dataURL = "data:image/jpeg;base64,\(base64)"
        let model = credential.visionModel.trimmingCharacters(in: .whitespacesAndNewlines)

        var request: URLRequest
        switch credential.transport {
        case .openAIChatCompletions(let baseURL):
            guard let endpoint = CustomModelParser.chatCompletionsURL(from: baseURL) else {
                throw MenuAnalysisFailure.requestFailed("接口或模型不存在")
            }
            request = URLRequest(url: endpoint)
            var payload: [String: Any] = [
                "model": model,
                "messages": [
                    [
                        "role": "user",
                        "content": [
                            ["type": "text", "text": prompt],
                            ["type": "image_url", "image_url": ["url": dataURL]],
                        ],
                    ],
                ],
            ]
            if let effort = effortOverride {
                let lowerBase = baseURL.lowercased()
                if lowerBase.contains("openrouter.ai") {
                    payload["reasoning"] = effort == .none ? ["enabled": false] : ["effort": effort.rawValue]
                } else if lowerBase.contains("deepseek.com") {
                    payload["thinking"] = ["type": effort == .none ? "disabled" : "enabled"]
                } else {
                    payload["reasoning_effort"] = effort.rawValue
                }
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        case .openAIResponsesAPI:
            guard let endpoint = URL(string: "https://api.openai.com/v1/responses") else {
                throw MenuAnalysisFailure.requestFailed("接口不可用")
            }
            request = URLRequest(url: endpoint)
            var payload: [String: Any] = [
                "model": model,
                "store": false,
                "stream": true,
                "input": [
                    [
                        "role": "user",
                        "content": [
                            ["type": "input_text", "text": prompt],
                            ["type": "input_image", "image_url": dataURL],
                        ],
                    ],
                ],
            ]
            if let effort = effortOverride {
                payload["reasoning"] = ["effort": effort.rawValue]
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        }

        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("Bearer \(credential.bearerToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in credential.extraHeaders {
            request.setValue(v, forHTTPHeaderField: k)
        }

        if case .openAIResponsesAPI = credential.transport {
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw MenuAnalysisFailure.requestFailed("连接超时")
            }
            guard (200 ..< 300).contains(http.statusCode) else {
                var errData = Data()
                for try await byte in bytes {
                    errData.append(byte)
                    if errData.count >= 4096 { break }
                }
                let parsed = CustomModelParser.parseHTTPErrorBody(errData, statusCode: http.statusCode)
                if parsed.isReasoningUnsupported, effortOverride != nil {
                    throw VisionRetryEffort.unsupported(parsed.detail)
                }
                throw MenuAnalysisFailure.requestFailed(parsed.detail)
            }
            var accumulated = ""
            for try await line in bytes.lines {
                try Task.checkCancellation()
                switch CustomModelParser.parseSSELine(line) {
                case .delta(let chunk):
                    accumulated += chunk
                case .done:
                    break
                case .failure(let message):
                    throw MenuAnalysisFailure.requestFailed(message)
                case .ignore:
                    continue
                }
            }
            guard !accumulated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MenuAnalysisFailure.requestFailed("返回格式不兼容")
            }
            return accumulated
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MenuAnalysisFailure.requestFailed("连接超时")
        }
        guard (200 ..< 300).contains(http.statusCode) else {
            let parsed = CustomModelParser.parseHTTPErrorBody(data, statusCode: http.statusCode)
            if parsed.isReasoningUnsupported, effortOverride != nil {
                throw VisionRetryEffort.unsupported(parsed.detail)
            }
            let bodyLower = (String(data: data, encoding: .utf8) ?? "").lowercased()
            if http.statusCode == 400 && (bodyLower.contains("image") || bodyLower.contains("vision") || bodyLower.contains("multimodal")) {
                throw MenuAnalysisFailure.visionUnsupported
            }
            throw MenuAnalysisFailure.requestFailed(parsed.detail)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MenuAnalysisFailure.requestFailed("返回格式不兼容")
        }
        if let choices = json["choices"] as? [[String: Any]],
           let message = choices.first?["message"] as? [String: Any],
           let content = message["content"] as? String {
            return content
        }
        if let text = CustomModelParser.extractResponsesAPIText(from: json) {
            return text
        }
        throw MenuAnalysisFailure.requestFailed("返回格式不兼容")
    }

    private static func buildMenuPrompt(targetLanguage: TranslationLanguage, ocrHints: [CameraTextBlock]) -> String {
        let ocrSection: String
        if !ocrHints.isEmpty {
            let lines = ocrHints.prefix(100).map { block in
                let x = String(format: "%.3f", block.normalizedRect.minX)
                let y = String(format: "%.3f", block.normalizedRect.minY)
                let w = String(format: "%.3f", block.normalizedRect.width)
                let h = String(format: "%.3f", block.normalizedRect.height)
                return "- [\(x),\(y),\(w),\(h)] \(block.sourceText)"
            }.joined(separator: "\n")
            ocrSection = """
            On-device OCR text lines extracted from this exact photo with normalized [x,y,w,h] bounding boxes (use these exact boxes for `textBox` and exact text to avoid typos or hallucinated dishes):
            \(lines)
            """
        } else {
            ocrSection = ""
        }

        return """
        Analyze this menu photo and respond with ONLY a valid JSON object (no markdown, no explanation).
        Target language for ALL `translatedName` and `category` values: \(targetLanguage.displayName) (\(targetLanguage.englishName)).
        \(ocrSection)
        Schema:
        {
          "isMenu": true/false,
          "detectedLanguageCode": "BCP-47 language code of text in photo, e.g. vi-VN, ja-JP, en-US, ko-KR, th-TH",
          "detectedCurrencyCode": "3-letter ISO currency code if prices appear, e.g. VND, JPY, USD, EUR, KRW, THB, CNY, or null",
          "dishes": [
            {
              "category": "Menu section/category translated into \(targetLanguage.englishName) matching the printed section heading (e.g. 主菜, 配菜, 加料, 饮品, 甜品, 前菜), or null only if the menu has no sections",
              "translatedName": "Natural, accurate dish name translated into \(targetLanguage.englishName) (MUST be in \(targetLanguage.englishName), NEVER left in the source language)",
              "originalName": "Exact dish name as printed on the menu",
              "originalPrice": 40000,
              "originalCurrency": "VND",
              "dishImageBox": [x, y, w, h] or null (ONLY if an actual photo/illustration of this dish appears in the image; normalized 0..1 top-left coordinates),
              "textBox": [x, y, w, h] (normalized 0..1 top-left coordinates enclosing this dish's name/price entry on the photo)
            }
          ],
          "fallbackParagraphs": ["If isMenu is false, provide translated text paragraphs from the photo in \(targetLanguage.englishName)"]
        }
        Strict rules:
        - NEVER invent or guess dishes that are not actually printed in the photo.
        - Include ONLY real orderable food/drink items. Strictly SKIP the restaurant name / shop sign / brand logo printed at the very top of the menu (above MENU / THỰC ĐƠN or the first section header, or next to SINCE 19xx / address / phone, such as "Phở Bát Đàn") — NEVER include a restaurant sign as a dish and NEVER assign a shared price from below to it. Also skip slogans ("SINCE 1984"), addresses ("ĐC:"), phone numbers ("ĐT:"), and section headers themselves ("MENU", "MÓN CHÍNH", "MÓN THÊM", "DRINKS").
        - Preserve the menu's original section categories in `category` translated into \(targetLanguage.englishName) (e.g. MÓN CHÍNH -> 主菜, MÓN THÊM / MÓN PHỤ -> 配菜, THỨC UỐNG / ĐỒ UỐNG -> 饮品, TRÁNG MIỆNG -> 甜品, APPETIZERS / STARTERS -> 前菜, MAINS -> 主菜, SIDES / EXTRAS -> 配菜 / 加料, DRINKS -> 饮品), keeping dishes strictly in original top-to-bottom / column-by-column order.
        - EVERY dish's `translatedName` MUST be authentic, accurate culinary \(targetLanguage.englishName) (e.g. Vietnamese PHỞ TÁI = 生牛肉河粉, PHỞ NẠM = 牛腩河粉, PHỞ GẦU = 牛胸肉河粉, PHỞ GÂN = 牛筋河粉, PHỞ BÒ VIÊN = 牛肉丸河粉, PHỞ THẬP CẨM = 综合牛肉河粉, PHỞ TÁI BẮP = 生牛肉牛腱河粉, QUẨY = 油条, TRỨNG CHẦN = 溏心蛋).
        - Copy each dish's exact printed price number > 0 (e.g. 40.000VND -> 40000 with currency "VND"; 50K on a Vietnamese menu -> 50000 with "VND"; for a price range like 50.000-60.000 use 50000). Use null (NEVER 0) if no price applies. When a vertical bar or bracket links one shared price (like 50K) to a group of dishes, assign that price to every dish in that group.
        - Do NOT include ingredient lists, allergen tags, or descriptions.
        - If the photo is NOT a restaurant/cafe/drink menu, set "isMenu": false, leave "dishes": [], and fill "fallbackParagraphs".
        - Set "dishImageBox" to null whenever a dish has no photo in the menu image.
        - All coordinates [x, y, w, h] must be normalized numbers in [0, 1] with origin at top-left.
        """
    }

    #if DEBUG
    static func debugFixtureMenu() -> MenuAnalysisResult {
        MenuAnalysisResult(
            isMenu: true,
            detectedLanguageCode: "ja-JP",
            detectedCurrencyCode: "JPY",
            dishes: [
                MenuDishItem(
                    translatedName: "特制浓厚豚骨拉面",
                    originalName: "特製濃厚豚骨ラーメン",
                    category: "主菜",
                    summary: "猪骨浓汤配叉烧、溏心蛋与海苔",
                    tags: ["招牌", "猪肉"],
                    originalPrice: 1280,
                    originalCurrency: "JPY",
                    dishImageBox: NormalizedBox(x: 0.05, y: 0.12, w: 0.34, h: 0.22),
                    textBox: NormalizedBox(x: 0.05, y: 0.12, w: 0.90, h: 0.22)
                ),
                MenuDishItem(
                    translatedName: "炸虾天妇罗拼盘",
                    originalName: "海老天ぷら盛り合わせ",
                    category: "主菜",
                    summary: "现炸鲜虾、香菇与时蔬配天妇罗蘸汁",
                    tags: ["海鲜", "甲壳类"],
                    originalPrice: 1580,
                    originalCurrency: "JPY",
                    dishImageBox: NormalizedBox(x: 0.05, y: 0.38, w: 0.34, h: 0.22),
                    textBox: NormalizedBox(x: 0.05, y: 0.38, w: 0.90, h: 0.22)
                ),
                MenuDishItem(
                    translatedName: "炙烤三文鱼籽盖饭",
                    originalName: "炙りサーモン親子丼",
                    category: "主菜",
                    summary: "炙烤三文鱼配新鲜鲑鱼籽与芥末",
                    tags: ["海鲜", "生食"],
                    originalPrice: 1420,
                    originalCurrency: "JPY",
                    dishImageBox: NormalizedBox(x: 0.05, y: 0.64, w: 0.34, h: 0.22),
                    textBox: NormalizedBox(x: 0.05, y: 0.64, w: 0.90, h: 0.22)
                ),
                MenuDishItem(
                    translatedName: "柚子胡椒毛豆",
                    originalName: "柚子胡椒枝豆",
                    category: "配菜",
                    summary: "微辛柚子胡椒拌盐煮毛豆",
                    tags: ["微辣", "素食"],
                    originalPrice: 480,
                    originalCurrency: "JPY",
                    dishImageBox: nil,
                    textBox: NormalizedBox(x: 0.05, y: 0.88, w: 0.44, h: 0.09)
                ),
            ],
            fallbackParagraphs: [],
            engineLabel: "模拟器演示",
            isDebugFixture: true
        )
    }
    #endif
}
