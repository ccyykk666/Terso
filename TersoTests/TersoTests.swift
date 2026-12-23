import UIKit
import Foundation
import Testing
@testable import Terso

@Suite("Terso Core Tests")
struct TersoTests {
    @Test("SSE parser extracts deltas, handles DONE, and ignores keepalives")
    func sseLineParsing() {
        let deltaLine = #"data: {"choices":[{"delta":{"content":"少し作業"}}]}"#
        #expect(CustomModelParser.parseSSELine(deltaLine) == .delta("少し作業"))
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
            modelName: "deepseek-chat"
        )
        let data = try JSONEncoder().encode(profile)
        let json = String(decoding: data, as: UTF8.self)
        #expect(!json.contains("apiKey"))
        #expect(!json.contains("secret"))
        let decoded = try JSONDecoder().decode(ModelProfile.self, from: data)
        #expect(decoded == profile)
    }

    @Test("Language swap and keyboard locale resolution stay consistent")
    @MainActor
    func languageSwapAndKeyboardLocale() {
        let suiteName = "terso.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state = AppState(defaults: defaults, keychain: KeychainStore(service: suiteName))
        state.selectSourceLanguage(.arabic)
        #expect(state.effectiveKeyboardLocale?.identifier == "ar-SA")
        #expect(state.keyboardBadgeText == "阿拉伯语键盘")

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
}

extension TersoTests {
    @Test("Native language search filters by name and code, preserves selection and resets empty state")
    @MainActor
    func nativeLanguageSearch() throws {
        let picker = LanguagePickerViewController(title: "源语言", languages: TranslationLanguage.sourceLanguages, selected: .arabic) { _ in }
        picker.loadViewIfNeeded()
        let search = try #require(picker.navigationItem.searchController)
        for query in ["阿拉伯语", "Arabic", "ar-SA"] {
            search.searchBar.text = query
            picker.updateSearchResults(for: search)
            #expect(picker.tableView(picker.tableView, numberOfRowsInSection: 0) == 1)
            let cell = picker.tableView(picker.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
            #expect(cell.accessoryType == .checkmark)
        }
        search.searchBar.text = "no-such-language"
        picker.updateSearchResults(for: search)
        #expect(picker.contentUnavailableConfiguration != nil)
        search.searchBar.text = ""
        picker.updateSearchResults(for: search)
        #expect(picker.contentUnavailableConfiguration == nil)
        #expect(picker.tableView(picker.tableView, numberOfRowsInSection: 0) == TranslationLanguage.sourceLanguages.count)
    }
}
