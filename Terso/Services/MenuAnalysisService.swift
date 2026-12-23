import Foundation
import FoundationModels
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
            let translated = (entry["translatedName"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let original = (entry["originalName"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !translated.isEmpty || !original.isEmpty else { continue }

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

            let price: Double?
            if let num = entry["originalPrice"] as? NSNumber {
                price = num.doubleValue >= 0 ? num.doubleValue : nil
            } else if let str = entry["originalPrice"] as? String {
                let cleaned = str.replacingOccurrences(of: ",", with: "")
                    .filter { $0.isNumber || $0 == "." }
                price = Double(cleaned)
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
        credential: ResolvedAICredential?,
        allowAppleIntelligenceVision: Bool,
        debugFixtureEnabled: Bool
    ) async throws -> MenuAnalysisResult {
        #if DEBUG
        if debugFixtureEnabled {
            try? await Task.sleep(for: .milliseconds(550))
            return Self.debugFixtureMenu()
        }
        #endif

        let normalized = image.tersoNormalizedUpright(maxDimension: 1500)
        guard let jpegData = normalized.jpegData(compressionQuality: 0.78) else {
            throw MenuAnalysisFailure.requestFailed("图片处理失败")
        }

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

        if let credential {
            do {
                let rawText = try await callCloudVision(
                    jpegData: jpegData,
                    prompt: prompt,
                    credential: credential
                )
                if let parsed = MenuAnalysisParser.parse(rawText: rawText, engineLabel: credential.badgeLabel) {
                    return parsed
                }
                throw MenuAnalysisFailure.requestFailed("菜单解析失败")
            } catch let failure as MenuAnalysisFailure {
                if allowAppleIntelligenceVision,
                   let appleResult = await tryApplePrivateCloudVision(image: normalized, prompt: prompt) {
                    return appleResult
                }
                throw failure
            } catch {
                if allowAppleIntelligenceVision,
                   let appleResult = await tryApplePrivateCloudVision(image: normalized, prompt: prompt) {
                    return appleResult
                }
                throw MenuAnalysisFailure.requestFailed("菜单解析失败")
            }
        }

        if allowAppleIntelligenceVision,
           let appleResult = await tryApplePrivateCloudVision(image: normalized, prompt: prompt) {
            return appleResult
        }

        throw MenuAnalysisFailure.missingAICredential
    }

    private func callCloudVision(
        jpegData: Data,
        prompt: String,
        credential: ResolvedAICredential
    ) async throws -> String {
        var effortsToTry: [ReasoningEffort?] = []
        if let configured = credential.reasoningEffort {
            effortsToTry.append(configured)
            if let fallback = configured.fallbackWhenRejected, fallback != configured {
                effortsToTry.append(fallback)
            }
        }
        effortsToTry.append(nil)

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

    /// Uses iOS 27 Private Cloud Compute server vision model ONLY (not the 4K on-device small model,
    /// which hallucinates dense multi-column menus).
    private func tryApplePrivateCloudVision(image: UIImage, prompt: String) async -> MenuAnalysisResult? {
        guard #available(iOS 27, *) else { return nil }
        let cloud = PrivateCloudComputeLanguageModel()
        if case .available = cloud.availability, !cloud.quotaUsage.isLimitReached, cloud.capabilities.contains(.vision) {
            let session = LanguageModelSession(model: cloud)
            let response = try? await session.respond {
                prompt
                Attachment(image)
            }
            if let response,
               let parsed = MenuAnalysisParser.parse(rawText: response.content, engineLabel: "Apple 私密云端") {
                return parsed
            }
        }
        return nil
    }

    private static func buildMenuPrompt(targetLanguage: TranslationLanguage, ocrHints: [CameraTextBlock]) -> String {
        let ocrSection: String
        if !ocrHints.isEmpty {
            let lines = ocrHints.prefix(40).map { block in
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
        - EVERY dish's `translatedName` MUST be translated into \(targetLanguage.englishName).
        - Copy each dish's exact printed price number (e.g. 40.000VND -> 40000 with currency "VND"; for a price range like 50.000-60.000 use the starting number 50000).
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
