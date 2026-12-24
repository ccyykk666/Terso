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

/// Pure, unit-tested JSON parser for structured menu vision responses.
nonisolated enum MenuAnalysisParser {
    static func parse(
        rawText: String,
        engineLabel: String
    ) -> MenuAnalysisResult? {
        guard let jsonString = extractJSONObject(from: rawText),
              let data = jsonString.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        let isMenu = (root["isMenu"] as? Bool) ?? ((root["dishes"] as? [[String: Any]])?.isEmpty == false)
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

        let rawDishes = root["dishes"] as? [[String: Any]] ?? []
        var dishes: [MenuDishItem] = []

        for entry in rawDishes {
            let translated = sanitizeDishName(entry["translatedName"] as? String ?? "")
            let original = sanitizeDishName(entry["originalName"] as? String ?? "")
            guard !translated.isEmpty || !original.isEmpty else { continue }
            if isLikelyNonDishHeaderOrMetadata(original) || isLikelyNonDishHeaderOrMetadata(translated) {
                continue
            }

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

    /// Rejects restaurant slogans, years ("SINCE 1984"), addresses/phones, and section headings ("MENU", "MÓN CHÍNH", "MÓN THÊM").
    static func isLikelyNonDishHeaderOrMetadata(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let lower = trimmed.lowercased()
        let folded = lower.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US"))

        if lower.contains("since 19") || lower.contains("since 20")
            || lower.hasPrefix("đc:") || lower.hasPrefix("dc:")
            || lower.hasPrefix("đt:") || lower.hasPrefix("dt:")
            || lower.hasPrefix("tel:") || lower.hasPrefix("hotline")
            || lower.contains("facebook.com") || lower.contains("instagram") {
            return true
        }

        let exactHeaders: Set<String> = [
            "menu", "thuc don", "mon chinh", "mon them", "mon phu", "thuc uong", "do uong", "nuoc uong",
            "主菜", "配菜", "加料", "加点", "饮品", "饮料", "甜品", "菜单", "招牌", "开胃菜", "小吃",
            "mains", "main course", "main dishes", "sides", "side dishes", "extras", "add-ons",
            "drinks", "beverages", "appetizers", "starters", "desserts", "food",
        ]
        if exactHeaders.contains(folded) || exactHeaders.contains(lower) {
            return true
        }
        return false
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
                        if let parsed = MenuAnalysisParser.parse(rawText: rawText, engineLabel: credential.badgeLabel) {
                            return parsed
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
        Menu OCR entries from a photo (already grouped by dish and same-row price):
        \(compactLines)

        Return ONLY valid JSON matching:
        {"isMenu":true,"detectedLanguageCode":"vi-VN","detectedCurrencyCode":"VND","dishes":[{"translatedName":"\(targetLanguage.displayName)菜名","originalName":"exact printed dish name","originalPrice":40000,"originalCurrency":"VND"}],"fallbackParagraphs":[]}
        Rules:
        - Include ONLY real orderable food/drink items present above. Strictly SKIP restaurant names, slogans (e.g. "SINCE 1984"), addresses ("ĐC:"), phone numbers ("ĐT:"), and section headers (e.g. "MENU", "MÓN CHÍNH", "MÓN THÊM", "DRINKS").
        - `originalName` must be a single clean printed dish name (NO prices, NO separators).
        - `translatedName` MUST be accurate, authentic culinary \(targetLanguage.displayName) (\(targetLanguage.englishName)) (e.g. PHỞ TÁI = 生牛肉河粉, PHỞ NẠM = 牛腩河粉, PHỞ GẦU = 牛胸肉河粉, PHỞ GÂN = 牛筋河粉, PHỞ BÒ VIÊN = 牛肉丸河粉, PHỞ THẬP CẨM = 综合牛肉河粉). Use the `translated:` hint whenever present.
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
            guard let parsed = MenuAnalysisParser.parse(rawText: latest, engineLabel: "Apple 智能") else {
                return nil
            }
            if parsed.isMenu && parsed.dishes.isEmpty {
                return nil
            }
            return parsed
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    /// Groups OCR blocks into compact column-ordered dish entries, merging adjacent bilingual lines
    /// (e.g. English + local language printed tightly together for the same dish), pairing each group
    /// strictly with its own row's price, and including any already-computed target-language translation.
    private static func buildCompactOCRMenuLines(from blocks: [CameraTextBlock]) -> String {
        let cleaned = blocks.filter { !$0.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !cleaned.isEmpty else { return "" }

        let priceBlocks = cleaned.filter { isLikelyPriceLine($0.sourceText) }
        let textBlocks = cleaned.filter {
            !isLikelyPriceLine($0.sourceText) && !MenuAnalysisParser.isLikelyNonDishHeaderOrMetadata($0.sourceText)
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

        struct DishEntryGroup {
            var primaryBlock: CameraTextBlock
            var secondaryBlock: CameraTextBlock?
            var minY: CGFloat
            var maxY: CGFloat
            var midX: CGFloat
            var minX: CGFloat
            var inLeftColumn: Bool
            var priceText: String?
        }

        var groups: [DishEntryGroup] = []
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

                // Check if the next block directly beneath is a bilingual companion line for the same dish
                // (tight vertical gap, aligned left edge, different detected language, and no separate price on both).
                var second: CameraTextBlock?
                if idx + 1 < colBlocks.count {
                    let next = colBlocks[idx + 1]
                    let gapY = next.normalizedRect.minY - first.normalizedRect.maxY
                    let maxAllowedGap = max(first.normalizedRect.height, next.normalizedRect.height) * 0.95
                    let alignedX = abs(next.normalizedRect.minX - first.normalizedRect.minX) < 0.08
                    let langA = dominantLanguageCode(first.sourceText)
                    let langB = dominantLanguageCode(next.sourceText)
                    let differentLang = (langA != nil && langB != nil && langA != langB)
                    let priceA = matchPrice(for: first, inLeftColumn: inLeftCol, prices: priceBlocks)
                    let priceB = matchPrice(for: next, inLeftColumn: inLeftCol, prices: priceBlocks)
                    let bothHaveDistinctPrices = (priceA != nil && priceB != nil && priceA?.id != priceB?.id)

                    if gapY >= -0.008 && gapY <= max(0.018, maxAllowedGap) && alignedX && differentLang && !bothHaveDistinctPrices {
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

                groups.append(DishEntryGroup(
                    primaryBlock: first,
                    secondaryBlock: second,
                    minY: groupMinY,
                    maxY: groupMaxY,
                    midX: first.normalizedRect.midX,
                    minX: first.normalizedRect.minX,
                    inLeftColumn: inLeftCol,
                    priceText: matchedPrice?.sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
                ))
            }
        }

        var lines: [String] = []
        var totalChars = 0
        for group in groups.prefix(34) {
            let orig = MenuAnalysisParser.sanitizeDishName(group.primaryBlock.sourceText)
            guard !orig.isEmpty else { continue }
            var parts = ["dish: \(orig)"]

            let bestTranslation: String? = {
                let firstTrans = group.primaryBlock.translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !firstTrans.isEmpty && firstTrans.caseInsensitiveCompare(group.primaryBlock.sourceText) != .orderedSame {
                    return firstTrans
                }
                if let sec = group.secondaryBlock {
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
            if let priceText = group.priceText, !priceText.isEmpty {
                parts.append("price: \(priceText)")
            }

            let line = "- " + parts.joined(separator: "; ")
            if totalChars + line.count > 1650 { break }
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

    private static func isLikelyPriceLine(_ raw: String) -> Bool {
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
        Target language for ALL `translatedName` values: \(targetLanguage.displayName) (\(targetLanguage.englishName)).
        \(ocrSection)
        Schema:
        {
          "isMenu": true/false,
          "detectedLanguageCode": "BCP-47 language code of text in photo, e.g. vi-VN, ja-JP, en-US, ko-KR, th-TH",
          "detectedCurrencyCode": "3-letter ISO currency code if prices appear, e.g. VND, JPY, USD, EUR, KRW, THB, CNY, or null",
          "dishes": [
            {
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
        - Include ONLY real orderable food/drink items. Strictly SKIP restaurant names, slogans (e.g. "SINCE 1984"), addresses ("ĐC:"), phone numbers ("ĐT:"), and section headers (e.g. "MENU", "MÓN CHÍNH", "MÓN THÊM", "DRINKS").
        - EVERY dish's `translatedName` MUST be authentic, accurate culinary \(targetLanguage.englishName) (e.g. Vietnamese PHỞ TÁI = 生牛肉河粉, PHỞ NẠM = 牛腩河粉, PHỞ GẦU = 牛胸肉河粉, PHỞ GÂN = 牛筋河粉, PHỞ BÒ VIÊN = 牛肉丸河粉, PHỞ THẬP CẨM = 综合牛肉河粉).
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
