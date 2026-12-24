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
    /// Auto-detects compact pipe-delimited streaming menu lines (`M|`, `C|`, `D|`, `T|`) first,
    /// falling back transparently to full JSON parsing (`parse`) when complete and non-pipe formatted.
    static func parseAuto(
        rawText: String,
        engineLabel: String,
        targetLanguage: TranslationLanguage = .chineseSimplified,
        isPartial: Bool = false
    ) -> MenuAnalysisResult? {
        if let compact = parseCompactLineProtocol(
            rawText: rawText,
            engineLabel: engineLabel,
            targetLanguage: targetLanguage,
            isPartial: isPartial
        ) {
            return compact
        }
        guard !isPartial else { return nil }
        return parse(rawText: rawText, engineLabel: engineLabel, targetLanguage: targetLanguage)
    }

    /// Parses the ultra-compact streaming pipe protocol (~75% fewer output tokens than JSON):
    /// - `M|<1|0>|<BCP-47 lang>|<ISO currency>`
    /// - `C|<category>`
    /// - `D|<translatedName>|<originalName>|<numericPrice?>` (optional 5th column `|<currency>`)
    /// - `T|<fallbackParagraph>`
    static func parseCompactLineProtocol(
        rawText: String,
        engineLabel: String,
        targetLanguage: TranslationLanguage = .chineseSimplified,
        isPartial: Bool = false
    ) -> MenuAnalysisResult? {
        let working: String
        if isPartial {
            guard let lastNewline = rawText.lastIndex(of: "\n") else { return nil }
            working = String(rawText[..<lastNewline])
        } else {
            working = rawText
        }

        let rawLines = working.components(separatedBy: .newlines)
        var matchedProtocolLine = false
        var explicitIsMenu: Bool?
        var detectedLang: String?
        var rootCurrency: String?
        var currentCategory: String?
        var dishes: [MenuDishItem] = []
        var fallbackParagraphs: [String] = []

        for rawLine in rawLines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("```") else { continue }

            let parts = line.split(separator: "|", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            guard parts.count >= 2 else { continue }

            let tag = parts[0].uppercased()
            switch tag {
            case "M":
                matchedProtocolLine = true
                let flag = parts[1].lowercased()
                if flag == "1" || flag == "true" || flag == "yes" {
                    explicitIsMenu = true
                } else if flag == "0" || flag == "false" || flag == "no" {
                    explicitIsMenu = false
                }
                if parts.count >= 3, !parts[2].isEmpty, parts[2].lowercased() != "null" {
                    detectedLang = parts[2]
                }
                if parts.count >= 4 {
                    rootCurrency = CurrencyInfo.normalizeCode(parts[3]) ?? rootCurrency
                }

            case "C":
                matchedProtocolLine = true
                let rawCat = parts.dropFirst().joined(separator: " ")
                currentCategory = canonicalizeCategory(rawCat, targetLanguage: targetLanguage)

            case "D":
                matchedProtocolLine = true
                guard parts.count >= 3 else { continue }
                let translated = sanitizeDishName(parts[1])
                let original = sanitizeDishName(parts[2])
                guard !translated.isEmpty || !original.isEmpty else { continue }
                if isLikelyNonDishHeaderOrMetadata(original) || isLikelyNonDishHeaderOrMetadata(translated) {
                    continue
                }
                let priceRaw = parts.count >= 4 ? parts[3] : ""
                let itemCurrency = (parts.count >= 5 ? CurrencyInfo.normalizeCode(parts[4]) : nil) ?? rootCurrency
                let price = parsePriceString(priceRaw, currencyCode: itemCurrency)

                dishes.append(MenuDishItem(
                    translatedName: translated.isEmpty ? original : translated,
                    originalName: original.isEmpty ? translated : original,
                    category: currentCategory,
                    originalPrice: price,
                    originalCurrency: itemCurrency
                ))

            case "T":
                matchedProtocolLine = true
                let paragraph = parts.dropFirst().joined(separator: "|").trimmingCharacters(in: .whitespacesAndNewlines)
                if !paragraph.isEmpty {
                    fallbackParagraphs.append(paragraph)
                }

            default:
                continue
            }
        }

        guard matchedProtocolLine else { return nil }

        let isMenu = explicitIsMenu ?? !dishes.isEmpty
        if !isMenu || (dishes.isEmpty && !fallbackParagraphs.isEmpty) {
            if isPartial && fallbackParagraphs.isEmpty { return nil }
            return MenuAnalysisResult(
                isMenu: false,
                detectedLanguageCode: detectedLang,
                detectedCurrencyCode: nil,
                dishes: [],
                fallbackParagraphs: fallbackParagraphs,
                engineLabel: engineLabel
            )
        }

        guard !dishes.isEmpty else { return nil }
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

    /// Parses positive numeric prices from compact strings (`"50000"`, `"50,000"`, `"40.000"`, `"50K"`, `"12.50"`).
    /// Returns `nil` for empty, zero, or non-numeric strings so `₫0` never appears.
    static func parsePriceString(_ raw: String, currencyCode: String? = nil) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower == "null" || lower == "none" || lower == "-" || lower == "n/a" {
            return nil
        }

        // Handle "50K" / "50k" shorthand (e.g. Vietnamese menus).
        if let kRange = lower.range(of: #"([0-9]+(?:[.,][0-9]+)?)\s*k\b"#, options: .regularExpression) {
            let numStr = String(lower[kRange])
                .replacingOccurrences(of: "k", with: "")
                .replacingOccurrences(of: ",", with: ".")
                .trimmingCharacters(in: .whitespaces)
            if let val = Double(numStr), val > 0 {
                return val * 1000.0
            }
        }

        // Handle European/Vietnamese dot-thousands like "40.000" or "120.000".
        let digitsAndSep = trimmed.filter { $0.isNumber || $0 == "." || $0 == "," }
        guard !digitsAndSep.isEmpty else { return nil }
        if digitsAndSep.range(of: #"^\d{1,3}(\.\d{3})+$"#, options: .regularExpression) != nil {
            let plain = digitsAndSep.replacingOccurrences(of: ".", with: "")
            if let val = Double(plain), val > 0 { return val }
        }

        let cleaned = digitsAndSep.replacingOccurrences(of: ",", with: "")
        if let val = Double(cleaned), val > 0 {
            return val
        }
        return nil
    }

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
        preencodedLowDetailJPEG: Data? = nil,
        credentials: [ResolvedAICredential],
        engineOrder: [TranslationEngine] = [.customModel, .appleIntelligence, .systemTranslation],
        debugFixtureEnabled: Bool,
        onPartialResult: (@Sendable (MenuAnalysisResult) -> Void)? = nil
    ) async throws -> MenuAnalysisResult {
        #if DEBUG
        if debugFixtureEnabled {
            try? await Task.sleep(for: .milliseconds(350))
            let fixture = Self.debugFixtureMenu()
            onPartialResult?(fixture)
            return fixture
        }
        #endif

        let hasOCRHints = !ocrHints.isEmpty
        let detailLevel = hasOCRHints ? "low" : "auto"
        let basePrompt = Self.buildMenuPrompt(targetLanguage: targetLanguage, ocrHints: ocrHints)
        let prompt: String
        if let custom = customPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            if custom.contains("\"isMenu\"") {
                prompt = custom
            } else {
                prompt = """
                \(basePrompt)
                Additional instructions from the user (must still strictly follow the output format above):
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
                let jpegData: Data?
                if hasOCRHints, let cached = preencodedLowDetailJPEG {
                    jpegData = cached
                } else {
                    let maxDim: CGFloat = hasOCRHints ? 768 : 1120
                    let quality: CGFloat = hasOCRHints ? 0.50 : 0.65
                    jpegData = image.tersoNormalizedUpright(maxDimension: maxDim).jpegData(compressionQuality: quality)
                }
                guard let jpegData else {
                    lastFailure = .requestFailed("图片处理失败")
                    continue
                }
                for credential in credentials {
                    try Task.checkCancellation()
                    do {
                        let rawText = try await callCloudVision(
                            jpegData: jpegData,
                            detailLevel: detailLevel,
                            prompt: prompt,
                            credential: credential,
                            ocrHints: ocrHints,
                            targetLanguage: targetLanguage,
                            onPartialResult: onPartialResult
                        )
                        if let parsed = MenuAnalysisParser.parseAuto(
                            rawText: rawText,
                            engineLabel: credential.badgeLabel,
                            targetLanguage: targetLanguage,
                            isPartial: false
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
                    targetLanguage: targetLanguage,
                    onPartialResult: onPartialResult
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
        targetLanguage: TranslationLanguage,
        onPartialResult: (@Sendable (MenuAnalysisResult) -> Void)? = nil
    ) async throws -> MenuAnalysisResult? {
        let model = SystemLanguageModel.default
        guard case .available = model.availability else { return nil }

        let compactLines = Self.buildCompactOCRMenuLines(from: ocrHints)
        guard !compactLines.isEmpty else { return nil }

        let instructions = """
        You are a strict, ultra-fast menu organizer. Convert ONLY the provided OCR menu entries into compact pipe-delimited lines.
        Never invent dishes or prices not present in the list.
        Every dish's translated name and category MUST be written in \(targetLanguage.displayName) (\(targetLanguage.englishName)).
        If a dish entry provides a `translated:` hint in \(targetLanguage.displayName), use or refine it directly.
        Merge bilingual lines describing the same dish into a single entry.
        Output ONLY raw pipe lines (`M|`, `C|`, `D|`, `T|`) — no markdown, no JSON, no commentary.
        """

        let prompt = """
        Menu OCR entries from a photo (already grouped by dish, section markers, and same-row price):
        \(compactLines)

        Output format (strictly one item per line):
        M|1|vi-VN|VND
        C|主菜
        D|生牛肉河粉|PHỞ TÁI|50000
        C|配菜
        D|油条|QUẨY|10000
        (If NOT a menu, output `M|0|lang|` followed by `T|<translated paragraph>` lines.)

        Rules:
        - `M|<1 or 0>|<BCP-47 lang>|<3-letter ISO currency or empty>` MUST be the first line.
        - `C|<category in \(targetLanguage.displayName)>` switches section whenever `[SECTION: ...]` appears (e.g. MÓN CHÍNH->主菜, MÓN THÊM/MÓN PHỤ->配菜, THỨC UỐNG->饮品, TRÁNG MIỆNG->甜品). Skip `C|` if no sections exist.
        - `D|<translatedName in \(targetLanguage.displayName)>|<exact printed dish name>|<numeric price > 0 or empty>` for each real orderable food/drink item ONLY.
        - Strictly SKIP restaurant names/signs at the top (e.g. "Phở Bát Đàn"), slogans ("SINCE 1984"), addresses ("ĐC:"), phones ("ĐT:"), and section headings themselves.
        - Use authentic culinary \(targetLanguage.displayName) (e.g. PHỞ TÁI=生牛肉河粉, PHỞ NẠM=牛腩河粉, PHỞ GẦU=牛胸肉河粉, PHỞ GÂN=牛筋河粉, PHỞ BÒ VIÊN=牛肉丸河粉, PHỞ THẬP CẨM=综合牛肉河粉, PHỞ TÁI BẮP=生牛肉牛腱河粉, QUẨY=油条, TRỨNG CHẦN=溏心蛋).
        - Prices must be plain digits > 0 (40.000VND->40000, 50K->50000); leave empty (NEVER 0) if unpriced. Apply shared bracketed price to every dish in that group.
        """

        do {
            let session = LanguageModelSession(model: model, instructions: instructions)
            var latest = ""
            var lastEmitTime: CFAbsoluteTime = 0
            var lastEmittedItemCount = 0
            let stream = session.streamResponse(to: prompt)
            for try await snapshot in stream {
                try Task.checkCancellation()
                latest = snapshot.content
                if let onPartialResult, latest.contains("\n") {
                    let now = CFAbsoluteTimeGetCurrent()
                    if now - lastEmitTime >= 0.08,
                       let partial = MenuAnalysisParser.parseCompactLineProtocol(
                           rawText: latest,
                           engineLabel: "Apple 智能",
                           targetLanguage: targetLanguage,
                           isPartial: true
                       ) {
                        let processed = MenuAnalysisParser.postProcess(
                            partial,
                            ocrHints: ocrHints,
                            targetLanguage: targetLanguage
                        )
                        let itemCount = processed.isMenu ? processed.dishes.count : processed.fallbackParagraphs.count
                        if itemCount > lastEmittedItemCount {
                            lastEmittedItemCount = itemCount
                            lastEmitTime = now
                            onPartialResult(processed)
                        }
                    }
                }
            }
            guard let parsed = MenuAnalysisParser.parseAuto(
                rawText: latest,
                engineLabel: "Apple 智能",
                targetLanguage: targetLanguage,
                isPartial: false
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
        detailLevel: String,
        prompt: String,
        credential: ResolvedAICredential,
        ocrHints: [CameraTextBlock],
        targetLanguage: TranslationLanguage,
        onPartialResult: (@Sendable (MenuAnalysisResult) -> Void)?
    ) async throws -> String {
        // Select the model's actual fastest supported reasoning level directly and skip any cached rejected levels.
        let hostKey = credential.transportHostKey
        let modelKey = credential.visionModel
        var effortsToTry: [ReasoningEffort?] = []
        if let fastest = credential.fastestReasoningEffort {
            if !ReasoningEffortRejectionCache.shared.isRejected(host: hostKey, model: modelKey, effort: fastest) {
                effortsToTry.append(fastest)
            }
            if let fallback = fastest.fallbackWhenRejected,
               fallback != fastest,
               !ReasoningEffortRejectionCache.shared.isRejected(host: hostKey, model: modelKey, effort: fallback) {
                effortsToTry.append(fallback)
            }
        }
        effortsToTry.append(nil)

        var lastError: MenuAnalysisFailure = .requestFailed("菜单解析失败")
        for effort in effortsToTry {
            do {
                return try await performCloudVisionAttempt(
                    jpegData: jpegData,
                    detailLevel: detailLevel,
                    prompt: prompt,
                    credential: credential,
                    effortOverride: effort,
                    ocrHints: ocrHints,
                    targetLanguage: targetLanguage,
                    onPartialResult: onPartialResult
                )
            } catch VisionRetryEffort.unsupported(let detail) {
                if let rejected = effort {
                    ReasoningEffortRejectionCache.shared.markRejected(
                        host: hostKey,
                        model: modelKey,
                        effort: rejected
                    )
                }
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
        detailLevel: String,
        prompt: String,
        credential: ResolvedAICredential,
        effortOverride: ReasoningEffort?,
        ocrHints: [CameraTextBlock],
        targetLanguage: TranslationLanguage,
        onPartialResult: (@Sendable (MenuAnalysisResult) -> Void)?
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
                "stream": true,
                "messages": [
                    [
                        "role": "user",
                        "content": [
                            ["type": "text", "text": prompt],
                            ["type": "image_url", "image_url": ["url": dataURL, "detail": detailLevel]],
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
                            ["type": "input_image", "image_url": dataURL, "detail": detailLevel],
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
        request.timeoutInterval = 35
        request.setValue("Bearer \(credential.bearerToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        for (k, v) in credential.extraHeaders {
            request.setValue(v, forHTTPHeaderField: k)
        }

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
            if AIChannelCooldownStore.shouldTriggerCooldown(statusCode: http.statusCode, errorMessage: parsed.detail) {
                AIChannelCooldownStore.shared.markCooldown(for: credential)
            }
            let bodyLower = (String(data: errData, encoding: .utf8) ?? "").lowercased()
            if http.statusCode == 400 && (bodyLower.contains("image") || bodyLower.contains("vision") || bodyLower.contains("multimodal")) {
                throw MenuAnalysisFailure.visionUnsupported
            }
            throw MenuAnalysisFailure.requestFailed(parsed.detail)
        }

        let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        if contentType.contains("application/json") {
            var rawBuffer = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                rawBuffer.append(byte)
            }
            guard let json = try? JSONSerialization.jsonObject(with: rawBuffer) as? [String: Any] else {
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

        var accumulated = ""
        var lastEmitTime: CFAbsoluteTime = 0
        var lastEmittedItemCount = 0

        for try await line in bytes.lines {
            try Task.checkCancellation()
            switch CustomModelParser.parseSSELine(line) {
            case .delta(let chunk):
                accumulated += chunk
                if let onPartialResult, chunk.contains("\n") {
                    let now = CFAbsoluteTimeGetCurrent()
                    if now - lastEmitTime >= 0.08,
                       let partial = MenuAnalysisParser.parseCompactLineProtocol(
                           rawText: accumulated,
                           engineLabel: credential.badgeLabel,
                           targetLanguage: targetLanguage,
                           isPartial: true
                       ) {
                        let processed = MenuAnalysisParser.postProcess(
                            partial,
                            ocrHints: ocrHints,
                            targetLanguage: targetLanguage
                        )
                        let itemCount = processed.isMenu ? processed.dishes.count : processed.fallbackParagraphs.count
                        if itemCount > lastEmittedItemCount {
                            lastEmittedItemCount = itemCount
                            lastEmitTime = now
                            onPartialResult(processed)
                        }
                    }
                }
            case .done:
                break
            case .failure(let message):
                if AIChannelCooldownStore.shouldTriggerCooldown(statusCode: nil, errorMessage: message) {
                    AIChannelCooldownStore.shared.markCooldown(for: credential)
                }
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

    private static func buildMenuPrompt(targetLanguage: TranslationLanguage, ocrHints: [CameraTextBlock]) -> String {
        let ocrSection: String
        if !ocrHints.isEmpty {
            let lines = ocrHints
                .filter { !$0.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .prefix(80)
                .map { block in
                    let x = String(format: "%.2f", block.normalizedRect.minX)
                    let y = String(format: "%.2f", block.normalizedRect.minY)
                    return "[\(x),\(y)] \(block.sourceText)"
                }
                .joined(separator: "\n")
            ocrSection = """
            High-res on-device OCR text with [x,y] top-left positions (rely on exact spelling here; use the image for layout, section grouping & shared prices):
            \(lines)
            """
        } else {
            ocrSection = ""
        }

        return """
        Analyze this menu photo. Output ONLY ultra-compact pipe-delimited lines (NO markdown, NO JSON, NO explanations).
        Target language for ALL dish names and categories: \(targetLanguage.displayName) (\(targetLanguage.englishName)).
        \(ocrSection)
        Exact line format:
        M|<1 if menu else 0>|<BCP-47 lang e.g. vi-VN>|<3-letter ISO currency e.g. VND or empty>
        C|<section category in \(targetLanguage.displayName)>
        D|<dish name in \(targetLanguage.displayName)>|<exact printed dish name>|<numeric price > 0 or empty>
        (If NOT a menu, output `M|0|<lang>|` followed by `T|<translated paragraph>` lines.)

        Example:
        M|1|vi-VN|VND
        C|主菜
        D|生牛肉河粉|PHỞ TÁI|50000
        D|生牛肉牛腱河粉|PHỞ TÁI BẮP|60000
        C|配菜
        D|油条|QUẨY|10000

        Strict rules:
        - NEVER invent dishes not printed in the photo.
        - Include ONLY real orderable food/drink items. Strictly SKIP top restaurant name/shop sign/brand logo above MENU / THỰC ĐƠN or the first section header (e.g. "Phở Bát Đàn"), slogans ("SINCE 1984"), addresses ("ĐC:"), phones ("ĐT:"), and section headings themselves. Never assign a shared price to a restaurant name.
        - Emit `C|<category>` in original menu order matching printed section headings translated into \(targetLanguage.displayName) (MÓN CHÍNH->主菜, MÓN THÊM/MÓN PHỤ->配菜, THỨC UỐNG/ĐỒ UỐNG->饮品, TRÁNG MIỆNG->甜品, APPETIZERS/STARTERS->前菜, MAINS->主菜, SIDES/EXTRAS->配菜/加料, DRINKS->饮品). Omit `C|` if the menu has no sections.
        - Use authentic culinary \(targetLanguage.displayName) (e.g. PHỞ TÁI=生牛肉河粉, PHỞ NẠM=牛腩河粉, PHỞ GẦU=牛胸肉河粉, PHỞ GÂN=牛筋河粉, PHỞ BÒ VIÊN=牛肉丸河粉, PHỞ THẬP CẨM=综合牛肉河粉, PHỞ TÁI BẮP=生牛肉牛腱河粉, QUẨY=油条, TRỨNG CHẦN=溏心蛋).
        - Prices must be plain positive numbers only (40.000VND->40000, 50K->50000, range 50.000-60.000->50000); leave empty (NEVER 0) if unpriced. Apply any shared bracketed/vertical-bar price to every dish in that group.
        - Do NOT output coordinates, descriptions, ingredients, or tags.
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
