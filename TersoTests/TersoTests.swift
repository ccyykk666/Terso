import Foundation
import Testing
import SwiftUI
import UIKit
@testable import Terso

@Suite("Terso Core Tests")
struct TersoTests {
    @Test("SSE parser handles Chat Completions, Responses API, DONE, and keepalives")
    func sseLineParsing() {
        let chatDelta = #"data: {"choices":[{"delta":{"content":"少し作業"}}]}"#
        #expect(CustomModelParser.parseSSELine(chatDelta) == .delta("少し作業"))

        let responsesDelta = #"data: {"type":"response.output_text.delta","delta":"Hello"}"#
        #expect(CustomModelParser.parseSSELine(responsesDelta) == .delta("Hello"))
        #expect(CustomModelParser.parseSSELine(#"data: {"type":"response.completed"}"#) == .done)
        #expect(CustomModelParser.parseSSELine(#"data: {"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded"}}}"#) == .failure("ChatGPT 共享额度已达上限"))

        let badEffort = Data(#"{"error":{"code":"unsupported_value","param":"reasoning.effort","message":"none is not supported"}}"#.utf8)
        let parsedErr = CustomModelParser.parseHTTPErrorBody(badEffort, statusCode: 400)
        #expect(parsedErr.isReasoningUnsupported == true)
        #expect(ReasoningEffort.none.fallbackWhenRejected == .low)
        #expect(ReasoningEffort.minimal.fallbackWhenRejected == .low)
        #expect(ModelPreset.openAI.defaultModelName == "gpt-6.2-sol")
        #expect(ModelPreset.deepSeek.defaultModelName == "deepseek-flash")
        #expect(ModelPreset.gemini.defaultModelName == "gemini-3.5-flash")
        #expect(ModelCatalogService.modelsURL(from: "https://api.openai.com/v1/")?.absoluteString == "https://api.openai.com/v1/models")

        #expect(CustomModelParser.parseSSELine("data: [DONE]") == .done)
        #expect(CustomModelParser.parseSSELine(": keepalive") == .ignore)
        #expect(CustomModelParser.parseSSELine("") == .ignore)
        #expect(CustomModelParser.parseSSELine("data: {malformed") == .ignore)
    }

    @Test("Structured section parser separates translation, pronunciation, and usage note")
    func sectionParsing() {
        let full = """
        少し作業をしたいので、窓際の静かな席をお願いできますか。
        [PRON] Sukoshi sagyō o shitai node, madogiwa no shizuka na seki o onegai dekimasu ka.
        [NOTE] 在咖啡馆或餐厅请店员安排座位时，「お願いできますか」比直译更温和地道。
        """
        let parsed = CustomModelParser.parseSections(full, isStreaming: false)
        #expect(parsed.translatedText == "少し作業をしたいので、窓際の静かな席をお願いできますか。")
        #expect(parsed.pronunciation == "Sukoshi sagyō o shitai node, madogiwa no shizuka na seki o onegai dekimasu ka.")
        #expect(parsed.usageNote == "在咖啡馆或餐厅请店员安排座位时，「お願いできますか」比直译更温和地道。")
    }

    @Test("Streaming section parser hides incomplete trailing tag prefixes")
    func streamingPartialTagMasking() {
        let partial = "Hello world\n[PR"
        let parsed = CustomModelParser.parseSections(partial, isStreaming: true)
        #expect(parsed.translatedText == "Hello world")
        #expect(parsed.pronunciation == nil)
    }

    @Test("HTTP status codes map to exact Chinese error messages")
    func httpErrorMapping() {
        #expect(CustomModelParser.mapHTTPStatus(401) == .unauthorized)
        #expect(CustomModelParser.mapHTTPStatus(403) == .unauthorized)
        #expect(CustomModelParser.mapHTTPStatus(404) == .notFound)
        #expect(CustomModelParser.mapHTTPStatus(429) == .rateLimited)
        #expect(CustomModelParser.mapHTTPStatus(504) == .networkTimeout)
        #expect(TranslationFailure.unauthorized.connectionTestMessage == "密钥无效或无权限")
        #expect(TranslationFailure.notFound.connectionTestMessage == "接口或模型不存在")
        #expect(TranslationFailure.rateLimited.connectionTestMessage == "请求受限或额度不足")
    }

    @Test("Chat completions URL normalizes trailing slashes and existing suffix")
    func urlNormalization() {
        #expect(
            CustomModelParser.chatCompletionsURL(from: "https://api.deepseek.com/v1/")?.absoluteString
                == "https://api.deepseek.com/v1/chat/completions"
        )
        #expect(
            CustomModelParser.chatCompletionsURL(from: "https://api.openai.com/v1/chat/completions")?.absoluteString
                == "https://api.openai.com/v1/chat/completions"
        )
        #expect(CustomModelParser.chatCompletionsURL(from: "not-a-url") == nil)
    }

    @Test("ModelProfile JSON persistence never encodes API keys")
    func profileSerializationExcludesSecrets() throws {
        let profile = ModelProfile(
            name: "常用模型",
            preset: .deepSeek,
            baseURL: "https://api.deepseek.com/v1",
            modelName: "deepseek-chat",
            visionModelName: "gpt-4o"
        )
        let data = try JSONEncoder().encode(profile)
        let json = String(decoding: data, as: UTF8.self)
        #expect(!json.contains("apiKey"))
        #expect(!json.contains("secret"))
        let decoded = try JSONDecoder().decode(ModelProfile.self, from: data)
        #expect(decoded == profile)
        #expect(decoded.effectiveVisionModelName == "gpt-4o")
    }

    @Test("SwiftUI translation and conversation editors retain the language keyboard preference")
    @MainActor
    func languageEditors() throws {
        let suite = "terso.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults, keychain: KeychainStore(service: suite))
        state.sourceLanguage = .arabic
        state.targetLanguage = .japanese
        state.topLanguage = .arabic
        state.bottomLanguage = .japanese
        state.autoSwitchKeyboard = true

        func editors(_ view: UIView) -> [LocalizedTextView] {
            if let editor = view as? LocalizedTextView { return [editor] }
            return view.subviews.flatMap { editors($0) }
        }

        func check<Screen: View>(_ screen: Screen) {
            let host = UIHostingController(rootView: screen)
            host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            let fields = editors(host.view)
            #expect(fields.count == 2)
            #expect(Set(fields.compactMap { $0.locale?.identifier }) == Set(["ar-SA", "ja-JP"]))
            #expect(fields.allSatisfy { $0.autoSwitchKeyboardEnabled })
            #expect(fields.first(where: { $0.locale?.identifier == "ar-SA" })?.textAlignment == .right)
        }

        check(TranslateScreen(appState: state))
        check(ConversationScreen(state: state))
    }

    @Test("Language search accepts native names, keyboard names and locale codes")
    func languageSearch() {
        #expect(TranslationLanguage.japanese.matchesSearch("日本語"))
        #expect(TranslationLanguage.english.matchesSearch("英文"))
        #expect(TranslationLanguage.english.matchesSearch("en_US"))
        #expect(!TranslationLanguage.french.matchesSearch("日本語"))
    }

    @Test("New input invalidates old output before debounce in both directions")
    @MainActor
    func editingTranslation() {
        let suite = "terso.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults, keychain: KeychainStore(service: suite))
        state.selectSourceLanguage(.autoDetect)
        state.selectTargetLanguage(.english)
        state.selectSourceLanguage(.english)
        #expect(state.targetLanguage == .chineseSimplified)

        state.translatedText = "旧译文"
        state.handleSourceTextChanged("Hello")
        #expect(state.isTranslating)
        #expect(state.activeOutputText.isEmpty)
        #expect(!state.commitActiveTranslationToFeed())
        state.cancelActiveTranslation()
        #expect(!state.isTranslating)
        #expect(state.sourceText == "Hello")

        state.handleTargetTextChanged("你好")
        #expect(state.activeOutputText.isEmpty)
        #expect(state.translatedText == "你好")
        state.clearSource()
        #expect(!state.isTranslating)
        #expect(state.translatedText.isEmpty)
    }

    @Test("Language swap, localized placeholders, and keyboard locale resolution stay consistent")
    @MainActor
    func languageSwapAndKeyboardLocale() {
        let suiteName = "terso.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state = AppState(defaults: defaults, keychain: KeychainStore(service: suiteName))
        state.selectSourceLanguage(.arabic)
        #expect(state.effectiveKeyboardLocale?.identifier == "ar-SA")
        #expect(state.keyboardBadgeText == "阿拉伯语键盘")
        #expect(TranslationLanguage.vietnamese.inputPlaceholder == "Nhập văn bản")
        #expect(TranslationLanguage.japanese.inputPlaceholder == "テキストを入力")
        #expect(TranslationLanguage.japanese.staffOrderOpeningPhrase == "こちらをお願いします")

        state.autoSwitchKeyboard = false
        #expect(state.effectiveKeyboardLocale == nil)
        #expect(state.keyboardBadgeText == nil)

        state.autoSwitchKeyboard = true
        state.selectSourceLanguage(.chineseSimplified)
        state.selectTargetLanguage(.japanese)
        state.swapLanguages()
        #expect(state.sourceLanguage == .japanese)
        #expect(state.targetLanguage == .chineseSimplified)
        #expect(state.effectiveKeyboardLocale?.identifier == "ja-JP")
    }

    @Test("MenuAnalysisParser parses structured menu JSON, filters tags, and handles non-menu fallback")
    func menuAnalysisParsing() throws {
        let fencedJSON = """
        ```json
        {
          "isMenu": true,
          "detectedLanguageCode": "ja-JP",
          "detectedCurrencyCode": "円",
          "dishes": [
            {
              "translatedName": "豚骨拉面",
              "originalName": "豚骨ラーメン",
              "summary": "浓汤叉烧拉面",
              "tags": ["招牌", "猪肉", "自定义无效标签", "辣"],
              "originalPrice": 1280,
              "originalCurrency": "JPY",
              "dishImageBox": [0.05, 0.10, 0.35, 0.25],
              "textBox": [0.05, 0.10, 0.90, 0.25]
            },
            {
              "translatedName": "毛豆",
              "originalName": "枝豆",
              "summary": "盐煮毛豆",
              "tags": ["素食"],
              "originalPrice": "480",
              "dishImageBox": [0.0, 0.0, 0.005, 0.005],
              "textBox": [0.1, 0.8, 0.4, 0.1]
            }
          ]
        }
        ```
        """
        let result = try #require(MenuAnalysisParser.parse(rawText: fencedJSON, engineLabel: "OpenRouter"))
        #expect(result.isMenu == true)
        #expect(result.detectedCurrencyCode == "JPY")
        #expect(result.dishes.count == 2)
        #expect(result.dishes[0].tags == ["招牌", "猪肉", "辣"])
        #expect(result.dishes[0].dishImageBox != nil)
        #expect(result.dishes[1].originalPrice == 480)
        // Too-small invalid box is rejected cleanly so no placeholder renders
        #expect(result.dishes[1].dishImageBox == nil)

        let nonMenu = #"{"isMenu":false,"fallbackParagraphs":["前方施工，请绕行。"]}"#
        let fallback = try #require(MenuAnalysisParser.parse(rawText: nonMenu, engineLabel: "ChatGPT"))
        #expect(fallback.isMenu == false)
        #expect(fallback.dishes.isEmpty)
        #expect(fallback.fallbackParagraphs == ["前方施工，请绕行。"])
    }

    @Test("ExchangeRateSnapshot converts currencies and formats attribution accurately")
    func exchangeRateConversion() throws {
        let snapshot = ExchangeRateSnapshot(
            baseCurrency: "USD",
            rates: ["USD": 1.0, "JPY": 150.0, "CNY": 7.2, "VND": 25000.0],
            sourceName: "ExchangeRate-API",
            updatedAt: Date(timeIntervalSince1970: 1_766_553_600),
            dateString: "2026-12-24"
        )
        let jpyToCny = try #require(snapshot.convert(amount: 1500, from: "JPY", to: "CNY"))
        #expect(abs(jpyToCny - 72.0) < 0.001)
        #expect(CurrencyInfo.info(for: "JPY").format(1280) == "¥1,280")
        #expect(snapshot.attributionText(isOfflineFallback: true).contains("离线缓存汇率"))
    }

    @Test("OAuthPKCE generates valid S256 challenge and parses callback queries")
    func oauthPKCEHelpers() throws {
        let pkce = OAuthPKCE.generate()
        #expect(!pkce.verifier.isEmpty)
        #expect(pkce.challenge == OAuthPKCE.sha256Base64URL(pkce.verifier))
        #expect(!pkce.challenge.contains("="))
        #expect(!pkce.challenge.contains("+"))
        #expect(!pkce.challenge.contains("/"))

        let url = try #require(URL(string: "terso://oauth-callback?code=abc123&state=xyz&client_id=oaiapp_test"))
        let params = OAuthPKCE.queryItems(from: url)
        #expect(params["code"] == "abc123")
        #expect(params["client_id"] == "oaiapp_test")

        let freshHost = OAuthPKCE.normalizeHostID(nil)
        #expect(freshHost.hasPrefix("urn:uuid:"))
        #expect(freshHost.count == 45)
        let migratedHost = OAuthPKCE.normalizeHostID("6ba7b810-9dad-11d1-80b4-0c004fd430c8")
        #expect(migratedHost == "urn:uuid:6ba7b810-9dad-11d1-80b4-0c004fd430c8")
        #expect(OAuthPKCE.normalizeHostID(migratedHost) == migratedHost)
    }

    @Test("Language search handles localized names, codes and empty results")
    func nativeLanguageSearch() {
        let languages = TranslationLanguage.sourceLanguages
        for term in ["阿拉伯语", "Arabic", "ar-SA"] {
            #expect(languages.filter { $0.matchesSearch(term) } == [.arabic])
        }
        #expect(!languages.contains { $0.matchesSearch("no-such-language") })
    }

    @Test("Engine priority drag-reorder, prompt management, home session cards, and dynamic reasoning levels work end-to-end")
    @MainActor
    func polishFeaturesAndDynamicReasoning() {
        let suiteName = "terso.tests.polish.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state = AppState(defaults: defaults, keychain: KeychainStore(service: suiteName))

        // 1. Engine priority reorder & persistence
        #expect(state.engineOrder == [.customModel, .appleIntelligence, .systemTranslation])
        state.moveEngine(from: 1, to: 0)
        #expect(state.engineOrder == [.appleIntelligence, .customModel, .systemTranslation])
        #expect(state.engineOrderSummary == "Apple 智能 › AI › 系统翻译")
        let reloaded = AppState(defaults: defaults, keychain: KeychainStore(service: suiteName))
        #expect(reloaded.engineOrder == [.appleIntelligence, .customModel, .systemTranslation])

        // 2. Prompt management, placeholder rendering, presets & reset
        let defaultApplePrompt = state.renderedPrompt(for: .appleIntelligence, source: .japanese, targetLanguage: .chineseSimplified)
        #expect(defaultApplePrompt.contains("Japanese"))
        #expect(defaultApplePrompt.contains("Simplified Chinese"))
        state.savePrompt("Translate {source} into {target} concisely.", for: .appleIntelligence)
        #expect(state.isPromptCustomized(for: .appleIntelligence) == true)
        #expect(state.renderedPrompt(for: .appleIntelligence, source: .japanese, targetLanguage: .english) == "Translate Japanese into English concisely.")
        state.savePromptPreset(name: "极简模式", target: .appleIntelligence, body: "Only output {target}.")
        #expect(state.savedPromptPresets.count == 1)
        state.resetPrompt(for: .appleIntelligence)
        #expect(state.isPromptCustomized(for: .appleIntelligence) == false)

        // 3. Home multi-card commit on Return
        state.sourceText = "おはようございます"
        state.translatedText = "早上好"
        state.lastUsedEngineLabel = "Apple 智能"
        #expect(state.commitActiveTranslationToFeed() == true)
        #expect(state.homeSessionCards.count == 1)
        #expect(state.homeSessionCards[0].sourceText == "おはようございます")
        #expect(state.homeSessionCards[0].translatedText == "早上好")
        #expect(state.sourceText.isEmpty)
        #expect(state.translatedText.isEmpty)

        // 4. Dynamic ChatGPT model reasoning levels (including xhigh & max) and auto-reconcile
        let sampleJSON: [String: Any] = [
            "models": [
                [
                    "slug": "gpt-6.3-astra",
                    "display_name": "GPT-6.3 Astra",
                    "visibility": "list",
                    "default_reasoning_level": "medium",
                    "supported_reasoning_levels": [
                        ["effort": "low", "description": "Fast"],
                        ["effort": "medium", "description": "Balanced"],
                        ["effort": "high", "description": "Deep"],
                        ["effort": "xhigh", "description": "Extra deep"],
                        ["effort": "max", "description": "Maximum"],
                    ],
                ],
            ],
        ]
        let parsedModels = ChatGPTModelParser.parseModels(from: sampleJSON)
        #expect(parsedModels.count == 1)
        #expect(parsedModels[0].supportedReasoningLevels == [.low, .medium, .high, .xhigh, .max])
        #expect(parsedModels[0].defaultReasoningLevel == .medium)
        #expect(ReasoningEffort.xhigh.displayName == "超高")
        #expect(ReasoningEffort.max.displayName == "最大")

        state.chatGPTState = .connected(subtitle: "user@example.com")
        state.preferredAIChannel = .chatGPT
        state.chatGPTAvailableModels = parsedModels
        state.reasoningEffort = .none
        state.chatGPTModelSlug = "gpt-6.3-astra"
        // Since gpt-6.3-astra doesn't list `.none`, effort automatically reconciles to its default `.medium`
        #expect(state.activeSupportedReasoningLevels == [.low, .medium, .high, .xhigh, .max])
        #expect(state.reasoningEffort == .medium)

        // OpenRouter model with supportsReasoning == false hides reasoning effort
        state.openRouterState = .connected(subtitle: "已登录")
        state.openRouterCatalog = [
            RemoteModelDescriptor(id: "openai/gpt-4o-mini", displayName: "GPT-4o Mini", supportsVision: true, supportsReasoning: false),
        ]
        state.preferredAIChannel = .openRouter
        state.openRouterTextModel = "openai/gpt-4o-mini"
        #expect(state.activeSupportedReasoningLevels.isEmpty)
    }

    @Test("MenuDishLocator matches dish originalName accurately against diacritic OCR lines and falls back cleanly")
    func menuDishLocatorAccuracy() throws {
        let ocrBlocks: [CameraTextBlock] = [
            CameraTextBlock(
                id: "1",
                sourceText: "Cơm Tấm Sườn Nướng",
                translatedText: "烤排骨碎米饭",
                normalizedRect: CGRect(x: 0.04, y: 0.28, width: 0.30, height: 0.05),
                backgroundRed: 1, backgroundGreen: 1, backgroundBlue: 1, usesLightText: false
            ),
            CameraTextBlock(
                id: "2",
                sourceText: "Phở Bò Đặc Biệt",
                translatedText: "招牌牛肉河粉",
                normalizedRect: CGRect(x: 0.52, y: 0.62, width: 0.26, height: 0.05),
                backgroundRed: 1, backgroundGreen: 1, backgroundBlue: 1, usesLightText: false
            ),
        ]

        // Even when AI omits or misplaces textBox, OCR matching locks directly onto the printed line.
        let phoDish = MenuDishItem(
            translatedName: "招牌牛肉河粉",
            originalName: "Pho Bo Dac Biet",
            textBox: NormalizedBox(x: 0.1, y: 0.1, w: 0.2, h: 0.05)
        )
        let located = try #require(MenuDishLocator.locateBox(for: phoDish, in: ocrBlocks))
        #expect(abs(located.x - 0.52) < 0.001)
        #expect(abs(located.y - 0.62) < 0.001)

        // When no OCR line matches, cleanly fall back to AI's textBox.
        let fallbackDish = MenuDishItem(
            translatedName: "炸春卷",
            originalName: "Cha Gio",
            textBox: NormalizedBox(x: 0.52, y: 0.26, w: 0.28, h: 0.05)
        )
        let fallbackBox = try #require(MenuDishLocator.locateBox(for: fallbackDish, in: ocrBlocks))
        #expect(abs(fallbackBox.y - 0.26) < 0.001)

        // Compact single-line height (< 0.02, e.g. PHỞ GÂN at h=0.017), OCR typo (PHỞ CÂN), and neighbor fallback.
        let denseMenuOCR: [CameraTextBlock] = [
            CameraTextBlock(
                id: "gau",
                sourceText: "PHỞ GẦU",
                translatedText: "牛肉粉丝汤",
                normalizedRect: CGRect(x: 0.06, y: 0.29, width: 0.22, height: 0.021),
                backgroundRed: 1, backgroundGreen: 1, backgroundBlue: 1, usesLightText: false
            ),
            CameraTextBlock(
                id: "gan",
                sourceText: "PHỞ CÂN",
                translatedText: "筋膜谱",
                normalizedRect: CGRect(x: 0.06, y: 0.32, width: 0.20, height: 0.017),
                backgroundRed: 1, backgroundGreen: 1, backgroundBlue: 1, usesLightText: false
            ),
            CameraTextBlock(
                id: "bovien",
                sourceText: "PHỞ BÒ VIÊN",
                translatedText: "牛肉丸",
                normalizedRect: CGRect(x: 0.06, y: 0.35, width: 0.26, height: 0.018),
                backgroundRed: 1, backgroundGreen: 1, backgroundBlue: 1, usesLightText: false
            ),
        ]
        let gauDish = MenuDishItem(translatedName: "牛胸肉河粉", originalName: "PHỞ GẦU")
        let ganDish = MenuDishItem(translatedName: "牛筋河粉", originalName: "PHỞ GÂN")
        let bovienDish = MenuDishItem(translatedName: "牛肉丸河粉", originalName: "PHỞ BÒ VIÊN")
        let ganLocated = try #require(MenuDishLocator.locateBox(for: ganDish, at: 1, in: [gauDish, ganDish, bovienDish], ocrBlocks: denseMenuOCR))
        #expect(abs(ganLocated.y - 0.32) < 0.001)
        #expect(abs(ganLocated.h - 0.017) < 0.001)
    }

    @Test("MenuAnalysisParser parses categories, groups sections in original order, and filters top restaurant signs")
    func menuCategoriesAndRestaurantSignFiltering() throws {
        // 1. Flat dishes with categories + section header accidentally emitted as a dish (must be skipped).
        let categorizedJSON = """
        {
          "isMenu": true,
          "detectedLanguageCode": "vi-VN",
          "detectedCurrencyCode": "VND",
          "dishes": [
            { "category": "MÓN CHÍNH", "translatedName": "主菜", "originalName": "MÓN CHÍNH", "originalPrice": null },
            { "category": "MÓN CHÍNH", "translatedName": "生牛肉河粉", "originalName": "PHỞ TÁI", "originalPrice": 50000 },
            { "category": "MÓN CHÍNH", "translatedName": "生牛肉牛腱河粉", "originalName": "PHỞ TÁI BẮP", "originalPrice": 60000 },
            { "category": "MÓN THÊM", "translatedName": "油条", "originalName": "QUẨY", "originalPrice": 10000 },
            { "category": "THỨC UỐNG", "translatedName": "冰茶", "originalName": "TRÀ ĐÁ", "originalPrice": 5000 }
          ]
        }
        """
        let parsed = try #require(MenuAnalysisParser.parse(rawText: categorizedJSON, engineLabel: "OpenRouter"))
        #expect(parsed.dishes.count == 4)
        #expect(parsed.dishes[0].category == "主菜")
        #expect(parsed.dishes[2].category == "配菜")
        #expect(parsed.dishes[3].category == "饮品")

        let sections = parsed.groupedSections
        #expect(sections.map(\.title) == ["主菜", "配菜", "饮品"])
        #expect(sections[0].dishes.map(\.originalName) == ["PHỞ TÁI", "PHỞ TÁI BẮP"])
        #expect(sections[1].dishes.map(\.originalName) == ["QUẨY"])
        #expect(sections[2].dishes.map(\.originalName) == ["TRÀ ĐÁ"])

        // 2. Nested `sections` array fallback also flattens cleanly while preserving category order.
        let nestedJSON = """
        {
          "isMenu": true,
          "detectedCurrencyCode": "JPY",
          "sections": [
            { "title": "Mains", "dishes": [{ "translatedName": "豚骨拉面", "originalName": "豚骨ラーメン", "originalPrice": 1200 }] },
            { "title": "Sides", "dishes": [{ "translatedName": "毛豆", "originalName": "枝豆", "originalPrice": 400 }] }
          ]
        }
        """
        let nestedParsed = try #require(MenuAnalysisParser.parse(rawText: nestedJSON, engineLabel: "OpenRouter"))
        #expect(nestedParsed.groupedSections.map(\.title) == ["主菜", "配菜"])

        // 3. Uncategorized dishes return a single untitled flat section without inventing fake headers.
        let flatResult = MenuAnalysisResult(
            isMenu: true,
            dishes: [
                MenuDishItem(translatedName: "牛肉河粉", originalName: "PHỞ BÒ"),
                MenuDishItem(translatedName: "鸡肉河粉", originalName: "PHỞ GÀ"),
            ]
        )
        #expect(flatResult.groupedSections.count == 1)
        #expect(flatResult.groupedSections[0].title == nil)
        #expect(flatResult.distinctCategoryTitles.isEmpty)

        // 4. Unpriced restaurant sign above `MENU` / `MÓN CHÍNH` (e.g. "Phở Bát Đàn") is reliably filtered out
        // even when AI wrongly assigns a shared price, while missing dish categories backfill from OCR headers.
        let ocrHints: [CameraTextBlock] = [
            CameraTextBlock(
                id: "sign", sourceText: "Phở Bát Đàn", translatedText: "笨蛋乐队",
                normalizedRect: CGRect(x: 0.25, y: 0.05, width: 0.50, height: 0.05),
                backgroundRed: 1, backgroundGreen: 1, backgroundBlue: 1, usesLightText: false
            ),
            CameraTextBlock(
                id: "menu", sourceText: "MENU", translatedText: "菜单",
                normalizedRect: CGRect(x: 0.40, y: 0.13, width: 0.20, height: 0.03),
                backgroundRed: 1, backgroundGreen: 1, backgroundBlue: 1, usesLightText: false
            ),
            CameraTextBlock(
                id: "h1", sourceText: "MÓN CHÍNH", translatedText: "主菜",
                normalizedRect: CGRect(x: 0.06, y: 0.19, width: 0.28, height: 0.025),
                backgroundRed: 1, backgroundGreen: 1, backgroundBlue: 1, usesLightText: false
            ),
            CameraTextBlock(
                id: "d1", sourceText: "PHỞ TÁI", translatedText: "生牛肉河粉",
                normalizedRect: CGRect(x: 0.06, y: 0.24, width: 0.22, height: 0.02),
                backgroundRed: 1, backgroundGreen: 1, backgroundBlue: 1, usesLightText: false
            ),
            CameraTextBlock(
                id: "p1", sourceText: "50K", translatedText: "50K",
                normalizedRect: CGRect(x: 0.40, y: 0.24, width: 0.08, height: 0.02),
                backgroundRed: 1, backgroundGreen: 1, backgroundBlue: 1, usesLightText: false
            ),
            CameraTextBlock(
                id: "h2", sourceText: "MÓN THÊM", translatedText: "配菜",
                normalizedRect: CGRect(x: 0.56, y: 0.19, width: 0.28, height: 0.025),
                backgroundRed: 1, backgroundGreen: 1, backgroundBlue: 1, usesLightText: false
            ),
            CameraTextBlock(
                id: "d2", sourceText: "QUẨY", translatedText: "油条",
                normalizedRect: CGRect(x: 0.56, y: 0.24, width: 0.16, height: 0.02),
                backgroundRed: 1, backgroundGreen: 1, backgroundBlue: 1, usesLightText: false
            ),
            CameraTextBlock(
                id: "p2", sourceText: "10K", translatedText: "10K",
                normalizedRect: CGRect(x: 0.86, y: 0.24, width: 0.08, height: 0.02),
                backgroundRed: 1, backgroundGreen: 1, backgroundBlue: 1, usesLightText: false
            ),
        ]
        let rawWithSign = MenuAnalysisResult(
            isMenu: true,
            detectedCurrencyCode: "VND",
            dishes: [
                MenuDishItem(translatedName: "笨蛋乐队", originalName: "Phở Bát Đàn", originalPrice: 50000, originalCurrency: "VND"),
                MenuDishItem(translatedName: "生牛肉河粉", originalName: "PHỞ TÁI", originalPrice: 50000, originalCurrency: "VND"),
                MenuDishItem(translatedName: "油条", originalName: "QUẨY", originalPrice: 10000, originalCurrency: "VND"),
            ]
        )
        let processed = MenuAnalysisParser.postProcess(rawWithSign, ocrHints: ocrHints, targetLanguage: .chineseSimplified)
        #expect(processed.dishes.map(\.originalName) == ["PHỞ TÁI", "QUẨY"])
        #expect(processed.dishes[0].category == "主菜")
        #expect(processed.dishes[1].category == "配菜")
        #expect(processed.groupedSections.map(\.title) == ["主菜", "配菜"])
    }

    @Test("Compact pipe menu streaming protocol parses incremental lines, prices, categories, and JSON fallback")
    func compactStreamingMenuProtocolParsing() throws {
        // 1. Incremental partial stream drops the incomplete trailing line cleanly.
        let partialStream = """
        M|1|vi-VN|VND
        C|MÓN CHÍNH
        D|生牛肉河粉|PHỞ TÁI|50000
        D|牛腩河粉|PHỞ NẠM|50
        """
        let partialResult = try #require(MenuAnalysisParser.parseCompactLineProtocol(
            rawText: partialStream,
            engineLabel: "OpenRouter",
            targetLanguage: .chineseSimplified,
            isPartial: true
        ))
        #expect(partialResult.isMenu == true)
        #expect(partialResult.detectedCurrencyCode == "VND")
        #expect(partialResult.dishes.count == 1)
        #expect(partialResult.dishes[0].translatedName == "生牛肉河粉")
        #expect(partialResult.dishes[0].category == "主菜")
        #expect(partialResult.dishes[0].originalPrice == 50000)

        // 2. Full compact pipe stream parses categories in order, K/dot-thousand prices, and skips 0/headers.
        let fullStream = """
        M|1|vi-VN|VND
        C|主菜
        D|生牛肉河粉|PHỞ TÁI|50K
        D|生牛肉牛腱河粉|PHỞ TÁI BẮP|60.000
        C|配菜
        D|油条|QUẨY|10,000
        D|清汤|NƯỚC DÙNG|0
        """
        let fullResult = try #require(MenuAnalysisParser.parseAuto(
            rawText: fullStream,
            engineLabel: "ChatGPT",
            targetLanguage: .chineseSimplified,
            isPartial: false
        ))
        #expect(fullResult.groupedSections.map(\.title) == ["主菜", "配菜"])
        #expect(fullResult.dishes.count == 4)
        #expect(fullResult.dishes[0].originalPrice == 50000)
        #expect(fullResult.dishes[1].originalPrice == 60000)
        #expect(fullResult.dishes[2].originalPrice == 10000)
        #expect(fullResult.dishes[3].originalPrice == nil)

        // 3. Non-menu compact pipe stream produces fallback paragraphs.
        let nonMenuPipe = """
        M|0|ja-JP|
        T|前方施工，请绕行。
        T|营业时间：10:00 - 22:00
        """
        let nonMenuResult = try #require(MenuAnalysisParser.parseAuto(
            rawText: nonMenuPipe,
            engineLabel: "OpenRouter",
            isPartial: false
        ))
        #expect(nonMenuResult.isMenu == false)
        #expect(nonMenuResult.fallbackParagraphs == ["前方施工，请绕行。", "营业时间：10:00 - 22:00"])

        // 4. Legacy / custom JSON prompt output seamlessly falls back through `parseAuto`.
        let legacyJSON = #"{"isMenu":true,"detectedCurrencyCode":"JPY","dishes":[{"category":"主菜","translatedName":"豚骨拉面","originalName":"豚骨ラーメン","originalPrice":1280}]}"#
        let jsonResult = try #require(MenuAnalysisParser.parseAuto(
            rawText: legacyJSON,
            engineLabel: "OpenRouter",
            isPartial: false
        ))
        #expect(jsonResult.dishes.count == 1)
        #expect(jsonResult.dishes[0].translatedName == "豚骨拉面")
        #expect(jsonResult.dishes[0].category == "主菜")
    }

    @Test("Fastest reasoning effort selection, rejection cache, and AI channel cooldown prioritization work accurately")
    func fastestReasoningAndCooldownStore() {
        // 1. Fastest reasoning effort picks lowest latency supported tier without guessing unsupported `.none`.
        #expect(ReasoningEffort.fastest(from: [.low, .medium, .high, .xhigh]) == .low)
        #expect(ReasoningEffort.fastest(from: [.none, .minimal, .low, .high]) == .none)
        #expect(ReasoningEffort.fastest(from: [.minimal, .low, .medium]) == .minimal)
        #expect(ReasoningEffort.fastest(from: [.medium, .high]) == .medium)
        #expect(ReasoningEffort.fastest(from: []) == nil)

        // 2. Rejection cache skips previously rejected `(host, model, effort)` tuples.
        let rejectionCache = ReasoningEffortRejectionCache()
        #expect(rejectionCache.isRejected(host: "api.openai.com", model: "gpt-6-luna", effort: .none) == false)
        rejectionCache.markRejected(host: "api.openai.com", model: "gpt-6-luna", effort: .none)
        #expect(rejectionCache.isRejected(host: "api.openai.com", model: "GPT-6-LUNA", effort: .none) == true)
        #expect(rejectionCache.isRejected(host: "api.openai.com", model: "gpt-6-luna", effort: .low) == false)
        rejectionCache.reset()
        #expect(rejectionCache.isRejected(host: "api.openai.com", model: "gpt-6-luna", effort: .none) == false)

        // 3. Cooldown store demotes broken/quota-limited channels and restores on expiry or manual reset.
        let cooldown = AIChannelCooldownStore()
        let chatGPT = ResolvedAICredential(
            channel: .chatGPT,
            badgeLabel: "ChatGPT",
            transport: .openAIResponsesAPI,
            bearerToken: "tok",
            textModel: "gpt-6-luna",
            visionModel: "gpt-6-luna",
            reasoningEffort: .low,
            fastestReasoningEffort: .low,
            extraHeaders: [:]
        )
        let openRouter = ResolvedAICredential(
            channel: .openRouter,
            badgeLabel: "OpenRouter",
            transport: .openAIChatCompletions(baseURL: "https://openrouter.ai/api/v1"),
            bearerToken: "key",
            textModel: "google/gemini-3.5-flash",
            visionModel: "google/gemini-3.5-flash",
            reasoningEffort: nil,
            fastestReasoningEffort: nil,
            extraHeaders: [:]
        )

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(AIChannelCooldownStore.shouldTriggerCooldown(statusCode: 429, errorMessage: "") == true)
        #expect(AIChannelCooldownStore.shouldTriggerCooldown(statusCode: 200, errorMessage: "ChatGPT 共享额度已达上限") == true)
        #expect(AIChannelCooldownStore.shouldTriggerCooldown(statusCode: 500, errorMessage: "temporary timeout") == false)

        cooldown.markCooldown(for: chatGPT, duration: 300, now: t0)
        let demoted = cooldown.prioritize([chatGPT, openRouter], now: t0.addingTimeInterval(60))
        #expect(demoted.map(\.channel) == [.openRouter, .chatGPT])

        // After 5-minute cooldown expires, original priority order resumes automatically.
        let recovered = cooldown.prioritize([chatGPT, openRouter], now: t0.addingTimeInterval(301))
        #expect(recovered.map(\.channel) == [.chatGPT, .openRouter])

        // Explicit channel reset (e.g. re-login / model switch / test connection) clears cooldown immediately.
        cooldown.markCooldown(for: chatGPT, duration: 300, now: t0)
        cooldown.clear(channel: .chatGPT)
        #expect(cooldown.isCoolingDown(chatGPT, now: t0.addingTimeInterval(10)) == false)
    }

    @Test("Photo local translation filters metadata/prices, merges dominant Latin language, and stops cleanly once covered")
    func photoLocalTranslationPolicyAndGrouping() {
        // 1. Metadata, menu titles, prices, and contact lines never enter untranslated residue.
        #expect(LocalTranslationBridge.isTranslatableOverlayText("MENU") == false)
        #expect(LocalTranslationBridge.isTranslatableOverlayText("SINCE 1984") == false)
        #expect(LocalTranslationBridge.isTranslatableOverlayText("50K") == false)
        #expect(LocalTranslationBridge.isTranslatableOverlayText("40.000VND") == false)
        #expect(LocalTranslationBridge.isTranslatableOverlayText("ĐC: 49 Bát Đàn") == false)
        #expect(LocalTranslationBridge.isTranslatableOverlayText("ĐT: 0912345678") == false)
        #expect(LocalTranslationBridge.isTranslatableOverlayText("PHỞ TÁI") == true)
        #expect(LocalTranslationBridge.isTranslatableOverlayText("QUẨY") == true)
        #expect(LocalTranslationBridge.isTranslatableOverlayText("豚骨ラーメン") == true)

        // 2. Vietnamese menu with short uppercase Latin words collapses into ONE single `vi-VN` group.
        let vietnameseMenuLines = [
            "PHỞ BÒ",
            "PHỞ TÁI",
            "PHỞ NẠM",
            "PHỞ GÂN",
            "BÒ VIÊN",
            "QUẨY",
            "TRÀ ĐÁ",
            "MÓN THÊM",
        ]
        let grouped = LocalTranslationBridge.groupAutoDetectedIndices(
            texts: vietnameseMenuLines,
            target: .chineseSimplified
        )
        #expect(grouped.groups.count == 1)
        #expect(grouped.groups[0].language.minimalIdentifier.lowercased().hasPrefix("vi"))
        #expect(grouped.groups[0].indices.count == vietnameseMenuLines.count)

        // 3. Hard stop policy: >= 65% local coverage (or <= 4 stubborn proper nouns with installed pack) stops immediately.
        #expect(LocalTranslationBridge.shouldStopAfterLocalTranslation(
            totalTranslatableCount: 20,
            translatedCount: 16,
            missingLanguagePack: false,
            remainingCount: 4
        ) == true)
        #expect(LocalTranslationBridge.shouldStopAfterLocalTranslation(
            totalTranslatableCount: 20,
            translatedCount: 13,
            missingLanguagePack: true,
            remainingCount: 7
        ) == true)
        #expect(LocalTranslationBridge.shouldStopAfterLocalTranslation(
            totalTranslatableCount: 20,
            translatedCount: 2,
            missingLanguagePack: true,
            remainingCount: 18
        ) == false)
    }

    @Test("LocalTranslationMemoryCache handles LRU eviction, language/source-mode isolation, and disk persistence")
    func localTranslationMemoryCacheBehavior() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("terso-memcache-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let cache = LocalTranslationMemoryCache(maxEntries: 3, persistenceURL: tempURL)
        cache.store(sourceText: "PHỞ TÁI", translatedText: "生牛肉河粉", source: .autoDetect, target: .chineseSimplified)
        cache.store(sourceText: "QUẨY", translatedText: "油条", source: .autoDetect, target: .chineseSimplified)
        cache.store(sourceText: "TRÀ ĐÁ", translatedText: "冰茶", source: .autoDetect, target: .chineseSimplified)

        // Normalization & lookup hit refreshes LRU recency for "PHỞ TÁI".
        #expect(cache.lookup(text: "  phở   tái ", source: .autoDetect, target: .chineseSimplified) == "生牛肉河粉")
        // Target language & explicit source language stay strictly isolated.
        #expect(cache.lookup(text: "PHỞ TÁI", source: .autoDetect, target: .english) == nil)
        #expect(cache.lookup(text: "PHỞ TÁI", source: .vietnamese, target: .chineseSimplified) == nil)

        // Adding a 4th item evicts the least recently used ("QUẨY"), keeping "PHỞ TÁI", "TRÀ ĐÁ", and "PHỞ GÂN".
        cache.store(sourceText: "PHỞ GÂN", translatedText: "牛筋河粉", source: .autoDetect, target: .chineseSimplified)
        #expect(cache.count == 3)
        #expect(cache.lookup(text: "QUẨY", source: .autoDetect, target: .chineseSimplified) == nil)
        #expect(cache.lookup(text: "PHỞ TÁI", source: .autoDetect, target: .chineseSimplified) == "生牛肉河粉")
        #expect(cache.lookup(text: "PHỞ GÂN", source: .autoDetect, target: .chineseSimplified) == "牛筋河粉")

        // Persistence round-trip preserves entries across launches.
        cache.flushToDiskSync()
        let reloaded = LocalTranslationMemoryCache(maxEntries: 3, persistenceURL: tempURL)
        #expect(reloaded.lookup(text: "PHỞ TÁI", source: .autoDetect, target: .chineseSimplified) == "生牛肉河粉")
        #expect(reloaded.lookup(text: "PHỞ GÂN", source: .autoDetect, target: .chineseSimplified) == "牛筋河粉")
    }

    @Test("Single-pass whole-page Latin grouping collapses homogenous menus and separates non-Latin scripts")
    func singlePassWholePageLatinGrouping() {
        let englishMenu = [
            "Grilled Ribeye Steak",
            "Classic Caesar Salad",
            "Creamy Mushroom Soup",
            "Roasted Garlic Bread",
            "Fresh Orange Juice",
            "Dark Chocolate Cake",
        ]
        let enGrouped = LocalTranslationBridge.groupAutoDetectedIndices(
            texts: englishMenu,
            target: .chineseSimplified
        )
        #expect(enGrouped.groups.count == 1)
        #expect(enGrouped.groups[0].language.minimalIdentifier.lowercased().hasPrefix("en"))
        #expect(enGrouped.groups[0].indices.count == englishMenu.count)

        let mixedMenu = [
            "特製濃厚豚骨ラーメン",
            "炙りサーモン親子丼",
            "Grilled Chicken Wings",
            "Fresh Lemonade",
        ]
        let mixedGrouped = LocalTranslationBridge.groupAutoDetectedIndices(
            texts: mixedMenu,
            target: .chineseSimplified
        )
        #expect(mixedGrouped.groups.count == 2)
        let prefixes = Set(mixedGrouped.groups.map {
            $0.language.minimalIdentifier.split(separator: "-").first.map(String.init)?.lowercased() ?? ""
        })
        #expect(prefixes.contains("ja"))
        #expect(prefixes.contains("en"))
    }

    @Test("Cloud photo batch splitter partitions into 1, 2, or 3 balanced streams with exact index reconstruction")
    func cloudPhotoBatchSplitterRanges() {
        #expect(TersoFastNetworkSession.splitBatchRanges(totalCount: 0).isEmpty)

        // < 10 -> 1 stream
        let small = TersoFastNetworkSession.splitBatchRanges(totalCount: 9)
        #expect(small == [0..<9])

        // 10...23 -> 2 parallel streams
        let medium = TersoFastNetworkSession.splitBatchRanges(totalCount: 15)
        #expect(medium.count == 2)
        #expect(medium.flatMap { Array($0) } == Array(0..<15))

        // >= 24 -> 3 parallel streams with exact contiguous index reconstruction
        let large = TersoFastNetworkSession.splitBatchRanges(totalCount: 29)
        #expect(large.count == 3)
        var reconstructed: [Int: String] = [:]
        for range in large {
            let chunk = Array(range)
            for (localOffset, globalIndex) in chunk.enumerated() {
                reconstructed[localOffset + range.lowerBound] = "item-\(globalIndex)"
            }
        }
        #expect(reconstructed.count == 29)
        for i in 0..<29 {
            #expect(reconstructed[i] == "item-\(i)")
        }
    }

    @Test("MenuAnalysisService builds compact metadata-filtered prompt and 512px low-detail JPEG")
    func menuPromptCompactionAnd512Preencode() throws {
        let ocrHints: [CameraTextBlock] = [
            CameraTextBlock(
                id: "1", sourceText: "SINCE 1984", translatedText: "SINCE 1984",
                normalizedRect: CGRect(x: 0.3, y: 0.05, width: 0.3, height: 0.03),
                backgroundRed: 1, backgroundGreen: 1, backgroundBlue: 1, usesLightText: false
            ),
            CameraTextBlock(
                id: "2", sourceText: "ĐT: 0912345678", translatedText: "ĐT: 0912345678",
                normalizedRect: CGRect(x: 0.3, y: 0.09, width: 0.3, height: 0.03),
                backgroundRed: 1, backgroundGreen: 1, backgroundBlue: 1, usesLightText: false
            ),
            CameraTextBlock(
                id: "3", sourceText: "MÓN CHÍNH", translatedText: "主菜",
                normalizedRect: CGRect(x: 0.06, y: 0.18, width: 0.28, height: 0.03),
                backgroundRed: 1, backgroundGreen: 1, backgroundBlue: 1, usesLightText: false
            ),
            CameraTextBlock(
                id: "4", sourceText: "PHỞ TÁI", translatedText: "生牛肉河粉",
                normalizedRect: CGRect(x: 0.06, y: 0.24, width: 0.22, height: 0.03),
                backgroundRed: 1, backgroundGreen: 1, backgroundBlue: 1, usesLightText: false
            ),
            CameraTextBlock(
                id: "5", sourceText: "50K", translatedText: "50K",
                normalizedRect: CGRect(x: 0.40, y: 0.24, width: 0.08, height: 0.03),
                backgroundRed: 1, backgroundGreen: 1, backgroundBlue: 1, usesLightText: false
            ),
        ]

        let prompt = MenuAnalysisService.buildMenuPrompt(
            targetLanguage: .chineseSimplified,
            ocrHints: ocrHints
        )
        #expect(!prompt.contains("SINCE 1984"))
        #expect(!prompt.contains("0912345678"))
        #expect(prompt.contains("MÓN CHÍNH"))
        #expect(prompt.contains("PHỞ TÁI"))
        #expect(prompt.contains("50K"))
        #expect(prompt.contains("M|<1|0>"))

        // Verify 512px low-detail JPEG helper produces a valid compact image <= 512px on longest edge.
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 1600))
        let testImage = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 1600))
        }
        let jpegData = try #require(MenuAnalysisService.lowDetailJPEGData(from: testImage))
        let decoded = try #require(UIImage(data: jpegData))
        #expect(max(decoded.size.width, decoded.size.height) <= 512)
        #expect(jpegData.count < 40_000)
    }

    @Test("PhotoOverlayTranslationStore keeps system and AI layers isolated with 0ms toggling and streaming fallback")
    func photoOverlayDualLayerStateMachine() {
        var store = PhotoOverlayTranslationStore()
        #expect(store.activeSource == .system)
        #expect(store.hasAITranslations == false)

        // Default system layer serves pure system translations.
        store.systemByIndex[0] = "筋膜谱"
        store.systemByIndex[1] = "油条"
        #expect(store.displayedTranslation(at: 0, sourceText: "PHỞ GÂN") == "筋膜谱")
        #expect(store.displayedTranslation(at: 1, sourceText: "QUẨY") == "油条")

        // Before AI translations exist, toggling stays in `.system`.
        #expect(store.toggleAISourceIfAvailable() == .system)

        // During AI streaming: index 0 has arrived from AI, index 1 has not yet arrived -> gracefully falls back to system.
        store.activeSource = .ai
        store.aiByIndex[0] = "牛筋河粉"
        #expect(store.hasAITranslations == true)
        #expect(store.displayedTranslation(at: 0, sourceText: "PHỞ GÂN") == "牛筋河粉")
        #expect(store.displayedTranslation(at: 1, sourceText: "QUẨY") == "油条")

        // 0ms toggle switches cleanly back to untouched system layer and back to AI layer.
        #expect(store.toggleAISourceIfAvailable() == .system)
        #expect(store.displayedTranslation(at: 0, sourceText: "PHỞ GÂN") == "筋膜谱")
        #expect(store.toggleAISourceIfAvailable() == .ai)
        #expect(store.displayedTranslation(at: 0, sourceText: "PHỞ GÂN") == "牛筋河粉")

        // If user was viewing Original photo (`wasShowingOriginal == true`), tapping AI activates `.ai` directly.
        store.activeSource = .system
        #expect(store.toggleAISourceIfAvailable(wasShowingOriginal: true) == .ai)
        #expect(store.displayedTranslation(at: 0, sourceText: "PHỞ GÂN") == "牛筋河粉")
    }

    @Test("PhotoAITranslationPlanner prioritizes top/large lines, skips metadata/prices, and deduplicates cleanly")
    func photoAITranslationPlannerOrderingAndDedup() {
        let blocks: [CameraTextBlock] = [
            CameraTextBlock(
                id: "b0", sourceText: "50K", translatedText: "50K",
                normalizedRect: CGRect(x: 0.70, y: 0.25, width: 0.12, height: 0.03),
                backgroundRed: 1, backgroundGreen: 1, backgroundBlue: 1, usesLightText: false
            ),
            CameraTextBlock(
                id: "b1", sourceText: "PHỞ GÂN", translatedText: "筋膜谱",
                normalizedRect: CGRect(x: 0.08, y: 0.45, width: 0.30, height: 0.03),
                backgroundRed: 1, backgroundGreen: 1, backgroundBlue: 1, usesLightText: false
            ),
            CameraTextBlock(
                id: "b2", sourceText: "MENU", translatedText: "MENU",
                normalizedRect: CGRect(x: 0.40, y: 0.05, width: 0.20, height: 0.05),
                backgroundRed: 1, backgroundGreen: 1, backgroundBlue: 1, usesLightText: false
            ),
            CameraTextBlock(
                id: "b3", sourceText: "PHỞ TÁI", translatedText: "生牛肉河粉",
                normalizedRect: CGRect(x: 0.08, y: 0.18, width: 0.34, height: 0.05),
                backgroundRed: 1, backgroundGreen: 1, backgroundBlue: 1, usesLightText: false
            ),
            CameraTextBlock(
                id: "b4", sourceText: "phở gân", translatedText: "",
                normalizedRect: CGRect(x: 0.08, y: 0.65, width: 0.30, height: 0.03),
                backgroundRed: 1, backgroundGreen: 1, backgroundBlue: 1, usesLightText: false
            ),
        ]

        let plan = PhotoAITranslationPlanner.makePlan(blocks: blocks)
        // Prices ("50K") and metadata ("MENU") are excluded; "PHỞ TÁI" (higher + taller) precedes "PHỞ GÂN".
        // Duplicate "PHỞ GÂN" / "phở gân" collapse into one unique input mapping to both block indices [1, 4].
        #expect(plan.uniqueInputs.count == 2)
        #expect(plan.uniqueGroups == [[3], [1, 4]])

        // PromptTarget menu label matches the decoupled "菜单识别" button copy.
        #expect(PromptTarget.menuVision.displayName == "菜单识别")
        #expect(PromptTarget.menuVision.shortName == "菜单识别")
    }

    @Test("Photo AI translation and menu recognition strictly honor user engineOrder and photo AI timeout floor")
    func photoAIEngineOrderAndTimeoutConfiguration() {
        #expect(
            PhotoAITranslationPlanner.orderedAIStages(from: [.customModel, .appleIntelligence, .systemTranslation])
                == [.cloudAI, .appleIntelligence]
        )
        #expect(
            PhotoAITranslationPlanner.orderedAIStages(from: [.appleIntelligence, .customModel, .systemTranslation])
                == [.appleIntelligence, .cloudAI]
        )
        #expect(
            PhotoAITranslationPlanner.orderedAIStages(from: [.systemTranslation, .appleIntelligence, .customModel])
                == [.appleIntelligence, .cloudAI]
        )
        #expect(
            PhotoAITranslationPlanner.orderedAIStages(from: [.systemTranslation, .customModel, .appleIntelligence])
                == [.cloudAI, .appleIntelligence]
        )
        #expect(
            PhotoAITranslationPlanner.orderedAIStages(from: [.systemTranslation])
                == [.cloudAI, .appleIntelligence]
        )

        #expect(PhotoAITranslationPlanner.effectivePhotoAITimeout(configured: 3.5) == 6.0)
        #expect(PhotoAITranslationPlanner.effectivePhotoAITimeout(configured: 6.0) == 6.0)
        #expect(PhotoAITranslationPlanner.effectivePhotoAITimeout(configured: 8.0) == 8.0)
        #expect(PhotoAITranslationPlanner.effectivePhotoAITimeout(configured: 12.0) == 12.0)
    }

    @Test("LiveScannerOverlayGeometry computes horizontal, tilted, clipped, and normalized quad layouts")
    func liveScannerOverlayGeometryAndLanguageMatching() throws {
        let container = CGRect(x: 0, y: 0, width: 390, height: 520)

        // 1. Nearly-horizontal quad (< 0.03 rad micro-jitter) snaps cleanly to 0 angle.
        let flat = try #require(LiveScannerOverlayGeometry.layout(
            topLeft: CGPoint(x: 80, y: 120),
            topRight: CGPoint(x: 220, y: 122), // atan2(2, 140) ≈ 0.0143 < 0.03
            bottomRight: CGPoint(x: 220, y: 146),
            bottomLeft: CGPoint(x: 80, y: 144),
            in: container
        ))
        #expect(flat.rotationAngle == 0)
        #expect(abs(flat.center.x - 150) < 0.5)
        #expect(abs(flat.center.y - 133) < 0.5)
        #expect(flat.size.width >= 140)
        #expect(flat.size.height >= 24)
        #expect(flat.normalizedRect.minX >= 0 && flat.normalizedRect.maxX <= 1)
        #expect(flat.normalizedRect.minY >= 0 && flat.normalizedRect.maxY <= 1)

        // 2. Noticeably tilted quad preserves positive slope angle (~15 degrees).
        let dx: CGFloat = 120
        let dy: CGFloat = 32
        let expectedAngle = atan2(dy, dx)
        let tilted = try #require(LiveScannerOverlayGeometry.layout(
            topLeft: CGPoint(x: 100, y: 160),
            topRight: CGPoint(x: 100 + dx, y: 160 + dy),
            bottomRight: CGPoint(x: 100 + dx - 6, y: 160 + dy + 24),
            bottomLeft: CGPoint(x: 94, y: 184),
            in: container
        ))
        #expect(abs(tilted.rotationAngle - expectedAngle) < 0.001)

        // 3. Quad overlapping bottom language capsule safe margin (y > 520 - 64 = 456) is filtered out.
        let underCapsule = LiveScannerOverlayGeometry.layout(
            topLeft: CGPoint(x: 100, y: 470),
            topRight: CGPoint(x: 260, y: 470),
            bottomRight: CGPoint(x: 260, y: 495),
            bottomLeft: CGPoint(x: 100, y: 495),
            in: container,
            bottomSafeMargin: 64
        )
        #expect(underCapsule == nil)

        // 4. Quad bleeding past left edge clamps center inside container and normalizedRect to [0, 1].
        let edgeClipped = try #require(LiveScannerOverlayGeometry.layout(
            topLeft: CGPoint(x: -10, y: 200),
            topRight: CGPoint(x: 90, y: 200),
            bottomRight: CGPoint(x: 90, y: 224),
            bottomLeft: CGPoint(x: -10, y: 224),
            in: container
        ))
        #expect(edgeClipped.center.x - edgeClipped.size.width * 0.5 >= 5.5)
        #expect(edgeClipped.normalizedRect.minX == 0)

        // 5. DataScanner language resolver handles autoDetect, exact match, Chinese script distinction, and unsupported fallback.
        let supported = ["en-US", "fr-FR", "zh-Hans", "zh-Hant", "ja-JP", "vi-VN"]
        #expect(LiveScannerOverlayGeometry.resolveScannerLanguages(for: .autoDetect, supported: supported) == [])
        #expect(LiveScannerOverlayGeometry.resolveScannerLanguages(for: .vietnamese, supported: supported) == ["vi-VN"])
        #expect(LiveScannerOverlayGeometry.resolveScannerLanguages(for: .chineseSimplified, supported: supported) == ["zh-Hans"])
        #expect(LiveScannerOverlayGeometry.resolveScannerLanguages(for: .chineseTraditional, supported: supported) == ["zh-Hant"])
        #expect(LiveScannerOverlayGeometry.resolveScannerLanguages(for: .hindi, supported: supported) == [])
    }
}
