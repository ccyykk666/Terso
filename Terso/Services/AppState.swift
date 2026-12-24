import Foundation
import SwiftData
import SwiftUI
import Translation
import UIKit

@Observable
@MainActor
final class AppState {
    enum InputSide: Equatable, Sendable {
        case source
        case target
    }

    // MARK: - Navigation & Sheets
    var selectedTab: TersoTab = .translate
    var isSettingsPresented = false
    var shouldOpenAddModelInSettings = false
    var isFullScreenPresented = false

    // MARK: - Preferences (UserDefaults, non-secret)
    var engineOrder: [TranslationEngine] {
        didSet {
            defaults.set(engineOrder.map(\.rawValue), forKey: Keys.engineOrder)
        }
    }
    var customPrompts: [PromptTarget: String] = [:]
    var savedPromptPresets: [SavedPromptPreset] = []
    var preferredAIChannel: AIProviderChannel {
        didSet {
            defaults.set(preferredAIChannel.rawValue, forKey: Keys.preferredAIChannel)
            reconcileReasoningEffortWithActiveModel()
        }
    }
    var aiTimeoutSeconds: Double {
        didSet { defaults.set(aiTimeoutSeconds, forKey: Keys.aiTimeoutSeconds) }
    }
    var appleTimeoutSeconds: Double {
        didSet { defaults.set(appleTimeoutSeconds, forKey: Keys.appleTimeoutSeconds) }
    }
    var reasoningEffort: ReasoningEffort {
        didSet { defaults.set(reasoningEffort.rawValue, forKey: Keys.reasoningEffort) }
    }
    var includeUsageNote: Bool {
        didSet { defaults.set(includeUsageNote, forKey: Keys.includeUsageNote) }
    }
    var autoSwitchKeyboard: Bool {
        didSet { defaults.set(autoSwitchKeyboard, forKey: Keys.autoSwitchKeyboard) }
    }
    var openRouterTextModel: String {
        didSet {
            defaults.set(openRouterTextModel, forKey: Keys.openRouterTextModel)
            AIChannelCooldownStore.shared.clear(channel: .openRouter)
            reconcileReasoningEffortWithActiveModel()
        }
    }
    var openRouterVisionModel: String {
        didSet {
            defaults.set(openRouterVisionModel, forKey: Keys.openRouterVisionModel)
            AIChannelCooldownStore.shared.clear(channel: .openRouter)
        }
    }
    var chatGPTModelSlug: String? {
        didSet {
            if let slug = chatGPTModelSlug {
                defaults.set(slug, forKey: Keys.chatGPTModelSlug)
            } else {
                defaults.removeObject(forKey: Keys.chatGPTModelSlug)
            }
            AIChannelCooldownStore.shared.clear(channel: .chatGPT)
            reconcileReasoningEffortWithActiveModel()
        }
    }
    var chatGPTAvailableModels: [ChatGPTModelOption] = [] {
        didSet {
            if let encoded = try? JSONEncoder().encode(chatGPTAvailableModels) {
                defaults.set(encoded, forKey: Keys.cachedChatGPTModels)
            }
        }
    }
    var isRefreshingChatGPTModels: Bool = false
    var chatGPTMissingPlanScope: Bool = false
    var chatGPTConnectionTest: ConnectionTestResult = .idle

    var openRouterCatalog: [RemoteModelDescriptor] = []
    var isRefreshingOpenRouterModels: Bool = false
    var openRouterConnectionTest: ConnectionTestResult = .idle
    var manualConnectionTest: ConnectionTestResult = .idle

    var lastAIErrorSummary: String?
    var preferredTargetCurrencyCode: String? {
        didSet {
            if let code = preferredTargetCurrencyCode {
                defaults.set(code, forKey: Keys.preferredTargetCurrencyCode)
            } else {
                defaults.removeObject(forKey: Keys.preferredTargetCurrencyCode)
            }
        }
    }
    #if DEBUG
    var debugFixtureEnabled: Bool {
        didSet {
            defaults.set(debugFixtureEnabled, forKey: Keys.debugFixtureEnabled)
            if !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                triggerTranslation(immediate: true)
            }
        }
    }
    #endif

    // MARK: - OAuth Account States
    var chatGPTState: OAuthAccountState = .disconnected
    var openRouterState: OAuthAccountState = .disconnected

    // MARK: - Exchange Rates (Cached daily in UserDefaults)
    var exchangeRates: ExchangeRateSnapshot?
    var isRefreshingRates: Bool = false
    var isUsingOfflineRates: Bool = false

    // MARK: - Language State (Tab 1)
    var sourceLanguage: TranslationLanguage = .japanese
    var targetLanguage: TranslationLanguage = .chineseSimplified
    var detectedSourceLanguage: TranslationLanguage?
    var activeKeyboardPrimaryLanguage: String?
    var activeInputSide: InputSide = .source

    // MARK: - Camera Language State (Tab 2)
    var cameraSourceLanguage: TranslationLanguage = .autoDetect
    var cameraTargetLanguage: TranslationLanguage = .chineseSimplified

    // MARK: - Translation Canvas State (Tab 1)
    var sourceText: String = ""
    var isSourceFocused: Bool = false
    var translatedText: String = ""
    var pronunciation: String?
    var usageNote: String?
    var isUsageNoteExpanded: Bool = false
    var isTranslating: Bool = false
    var isUsingDebugFixtureOutput: Bool = false
    var lastUsedEngine: TranslationEngine = .systemTranslation
    var lastUsedEngineLabel: String?
    var currentFailure: TranslationFailure?
    var activeRecordID: UUID?
    var isCurrentFavorite: Bool = false
    var homeSessionCards: [HomeSessionCard] = []
    var toastMessage: String?
    var phrasebookVersion: Int = 0
    var keyboardToastText: String?
    private var keyboardToastTask: Task<Void, Never>?

    // MARK: - System Translation Bridge (Apple Translation framework)
    var systemTranslationConfiguration: TranslationSession.Configuration?
    private var pendingSystemRequestID: UUID?
    private var pendingSystemText: String?
    private var pendingSystemConversationTurnID: UUID?
    private var pendingSystemDirection: InputSide = .source
    private var pendingSystemContinuation: CheckedContinuation<String?, Never>?

    // Batch camera system translation bridge (zero cloud quota)
    var cameraSystemTranslationConfiguration: TranslationSession.Configuration?
    private var pendingCameraBatchTexts: [String]?
    private var pendingCameraBatchContinuation: CheckedContinuation<[String]?, Never>?

    // MARK: - Conversation State (Tab 3)
    var topLanguage: TranslationLanguage = .japanese
    var bottomLanguage: TranslationLanguage = .chineseSimplified
    var isTopFlipped: Bool = true
    var autoSpeakConversation: Bool = false
    var conversationTurns: [ConversationTurn] = []
    var conversationFallbackBanner: String?

    // MARK: - Custom Model Profiles (metadata in UserDefaults; keys ONLY in Keychain)
    var modelProfiles: [ModelProfile] = []
    var activeModelProfileID: UUID? {
        didSet {
            if let id = activeModelProfileID {
                defaults.set(id.uuidString, forKey: Keys.activeProfileID)
            } else {
                defaults.removeObject(forKey: Keys.activeProfileID)
            }
        }
    }

    // MARK: - Runtime Engine Availability
    var appleIntelligenceAvailability: AppleIntelligenceAvailability = .deviceNotEligible

    // MARK: - Services
    let keychain: KeychainStore
    let oauthService: OAuthAuthService
    let customModelService: CustomModelService
    let modelCatalogService: ModelCatalogService
    let menuAnalysisService: MenuAnalysisService
    let exchangeRateService: ExchangeRateService
    let appleIntelligenceService = AppleIntelligenceService()
    let speechSynthesizer = SpeechSynthesizerManager()
    let speechRecognizer = SpeechRecognizerManager()

    private let defaults: UserDefaults
    private var activeTranslationTask: Task<Void, Never>?
    private var activeRequestID = UUID()
    private var debounceTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    var modelContext: ModelContext?

    private enum Keys {
        static let engineOrder = "terso.v3.engineOrder"
        static let customPrompts = "terso.v3.customPrompts"
        static let savedPromptPresets = "terso.v3.savedPromptPresets"
        static let preferredAIChannel = "terso.v3.preferredAIChannel"
        static let aiTimeoutSeconds = "terso.v3.aiTimeoutSeconds"
        static let appleTimeoutSeconds = "terso.v3.appleTimeoutSeconds"
        static let reasoningEffort = "terso.v3.reasoningEffort"
        static let includeUsageNote = "terso.includeUsageNote"
        static let autoSwitchKeyboard = "terso.autoSwitchKeyboard"
        static let openRouterTextModel = "terso.v3.openRouterTextModel"
        static let openRouterVisionModel = "terso.v3.openRouterVisionModel"
        static let chatGPTModelSlug = "terso.v3.chatGPTModelSlug"
        static let cachedChatGPTModels = "terso.v3.cachedChatGPTModels"
        static let preferredTargetCurrencyCode = "terso.v3.preferredTargetCurrencyCode"
        static let cachedExchangeRates = "terso.v3.cachedExchangeRates"
        static let profiles = "terso.modelProfiles"
        static let activeProfileID = "terso.activeProfileID"
        static let debugFixtureEnabled = "terso.debugFixtureEnabled"
    }

    init(
        defaults: UserDefaults = .standard,
        keychain: KeychainStore = KeychainStore(),
        customModelService: CustomModelService = CustomModelService(),
        modelCatalogService: ModelCatalogService = ModelCatalogService(),
        menuAnalysisService: MenuAnalysisService = MenuAnalysisService(),
        exchangeRateService: ExchangeRateService = ExchangeRateService()
    ) {
        self.defaults = defaults
        self.keychain = keychain
        self.oauthService = OAuthAuthService(keychain: keychain, defaults: defaults)
        self.customModelService = customModelService
        self.modelCatalogService = modelCatalogService
        self.menuAnalysisService = menuAnalysisService
        self.exchangeRateService = exchangeRateService

        let defaultOrder: [TranslationEngine] = [.customModel, .appleIntelligence, .systemTranslation]
        if let savedRaw = defaults.stringArray(forKey: Keys.engineOrder) {
            var normalized = savedRaw.compactMap(TranslationEngine.init(rawValue:))
            for engine in defaultOrder where !normalized.contains(engine) {
                normalized.append(engine)
            }
            self.engineOrder = normalized
        } else {
            self.engineOrder = defaultOrder
        }

        if let rawDict = defaults.dictionary(forKey: Keys.customPrompts) as? [String: String] {
            var loaded: [PromptTarget: String] = [:]
            for (k, v) in rawDict {
                if let target = PromptTarget(rawValue: k) {
                    loaded[target] = v
                }
            }
            self.customPrompts = loaded
        }
        if let presetsData = defaults.data(forKey: Keys.savedPromptPresets),
           let decodedPresets = try? JSONDecoder().decode([SavedPromptPreset].self, from: presetsData) {
            self.savedPromptPresets = decodedPresets
        }

        self.preferredAIChannel = defaults.string(forKey: Keys.preferredAIChannel)
            .flatMap(AIProviderChannel.init(rawValue:)) ?? .chatGPT
        let savedAITimeout = defaults.double(forKey: Keys.aiTimeoutSeconds)
        self.aiTimeoutSeconds = savedAITimeout > 0 ? savedAITimeout : 3.5
        let savedAppleTimeout = defaults.double(forKey: Keys.appleTimeoutSeconds)
        self.appleTimeoutSeconds = savedAppleTimeout > 0 ? savedAppleTimeout : 2.5
        self.reasoningEffort = defaults.string(forKey: Keys.reasoningEffort)
            .map(ReasoningEffort.init(rawValue:))
            .flatMap { $0.rawValue.isEmpty ? nil : $0 } ?? .low

        self.includeUsageNote = defaults.object(forKey: Keys.includeUsageNote) as? Bool ?? true
        self.autoSwitchKeyboard = defaults.object(forKey: Keys.autoSwitchKeyboard) as? Bool ?? true
        self.openRouterTextModel = defaults.string(forKey: Keys.openRouterTextModel)
            ?? OpenRouterModelOption.textPresets[0].id
        self.openRouterVisionModel = defaults.string(forKey: Keys.openRouterVisionModel)
            ?? OpenRouterModelOption.visionPresets[0].id
        self.chatGPTModelSlug = defaults.string(forKey: Keys.chatGPTModelSlug)
        if let modelsData = defaults.data(forKey: Keys.cachedChatGPTModels),
           let decodedModels = try? JSONDecoder().decode([ChatGPTModelOption].self, from: modelsData) {
            self.chatGPTAvailableModels = decodedModels
        }
        self.preferredTargetCurrencyCode = defaults.string(forKey: Keys.preferredTargetCurrencyCode)

        #if DEBUG
        self.debugFixtureEnabled = defaults.object(forKey: Keys.debugFixtureEnabled) as? Bool ?? false
        #endif

        if let data = defaults.data(forKey: Keys.profiles),
           let decoded = try? JSONDecoder().decode([ModelProfile].self, from: data) {
            self.modelProfiles = decoded
        }
        if let rawID = defaults.string(forKey: Keys.activeProfileID),
           let uuid = UUID(uuidString: rawID),
           self.modelProfiles.contains(where: { $0.id == uuid }) {
            self.activeModelProfileID = uuid
        } else {
            self.activeModelProfileID = self.modelProfiles.first?.id
        }

        if let ratesData = defaults.data(forKey: Keys.cachedExchangeRates),
           let snapshot = try? JSONDecoder().decode(ExchangeRateSnapshot.self, from: ratesData) {
            self.exchangeRates = snapshot
        }

        reloadOAuthStates()
        refreshAppleIntelligenceAvailability()
    }

    // MARK: - Computed Properties

    var engineOrderSummary: String {
        engineOrder.map(\.displayName).joined(separator: " › ")
    }

    func moveEngine(from sourceIndex: Int, to destinationIndex: Int) {
        guard engineOrder.indices.contains(sourceIndex),
              engineOrder.indices.contains(destinationIndex),
              sourceIndex != destinationIndex
        else { return }
        var updated = engineOrder
        let item = updated.remove(at: sourceIndex)
        updated.insert(item, at: destinationIndex)
        engineOrder = updated
    }

    func resetEngineOrder() {
        engineOrder = [.customModel, .appleIntelligence, .systemTranslation]
    }

    // MARK: - Prompt Management

    func promptTemplate(for target: PromptTarget) -> String {
        if let custom = customPrompts[target]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        return target.defaultTemplate
    }

    func isPromptCustomized(for target: PromptTarget) -> Bool {
        guard let custom = customPrompts[target]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty else {
            return false
        }
        return custom != target.defaultTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasAnyCustomPrompt: Bool {
        PromptTarget.allCases.contains { isPromptCustomized(for: $0) }
    }

    func savePrompt(_ text: String, for target: PromptTarget) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == target.defaultTemplate.trimmingCharacters(in: .whitespacesAndNewlines) {
            customPrompts.removeValue(forKey: target)
        } else {
            customPrompts[target] = trimmed
        }
        persistCustomPrompts()
    }

    func resetPrompt(for target: PromptTarget) {
        customPrompts.removeValue(forKey: target)
        persistCustomPrompts()
    }

    func savePromptPreset(name: String, target: PromptTarget, body: String) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !cleanBody.isEmpty else { return }
        if let idx = savedPromptPresets.firstIndex(where: { $0.name == cleanName && $0.target == target }) {
            savedPromptPresets[idx].body = cleanBody
            savedPromptPresets[idx].updatedAt = .now
        } else {
            savedPromptPresets.insert(SavedPromptPreset(name: cleanName, target: target, body: cleanBody), at: 0)
        }
        persistPromptPresets()
    }

    func applyPromptPreset(_ preset: SavedPromptPreset) {
        savePrompt(preset.body, for: preset.target)
        showToast("已应用「\(preset.name)」")
    }

    func deletePromptPreset(_ preset: SavedPromptPreset) {
        savedPromptPresets.removeAll { $0.id == preset.id }
        persistPromptPresets()
    }

    func renderedPrompt(
        for target: PromptTarget,
        source: TranslationLanguage? = nil,
        targetLanguage: TranslationLanguage,
        includeUsageNote: Bool = false
    ) -> String {
        let template = promptTemplate(for: target)
        return PromptTarget.render(
            template: template,
            source: source,
            target: targetLanguage,
            includeUsageNote: includeUsageNote
        )
    }

    private func persistCustomPrompts() {
        var dict: [String: String] = [:]
        for (k, v) in customPrompts {
            dict[k.rawValue] = v
        }
        defaults.set(dict, forKey: Keys.customPrompts)
    }

    private func persistPromptPresets() {
        if let data = try? JSONEncoder().encode(savedPromptPresets) {
            defaults.set(data, forKey: Keys.savedPromptPresets)
        }
    }

    // MARK: - Home Multi-Card Session Feed

    /// Commits the current completed translation card to the top of `homeSessionCards`
    /// and resets the top active bilingual editor for the next sentence.
    @discardableResult
    func commitActiveTranslationToFeed() -> Bool {
        let srcText = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        let dstText = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !srcText.isEmpty, !dstText.isEmpty else { return false }

        let srcLang = effectiveSourceLanguage
        let dstLang = targetLanguage

        if activeRecordID == nil {
            persistRecord(
                sourceText: srcText,
                output: TranslationOutput(
                    translatedText: dstText,
                    pronunciation: pronunciation,
                    usageNote: usageNote,
                    isDebugFixture: isUsingDebugFixtureOutput
                ),
                source: srcLang,
                target: dstLang,
                engine: lastUsedEngine,
                engineDetail: lastUsedEngineLabel ?? lastUsedEngine.displayName
            )
        }

        let card = HomeSessionCard(
            sourceLanguage: srcLang,
            targetLanguage: dstLang,
            sourceText: srcText,
            translatedText: dstText,
            pronunciation: pronunciation,
            usageNote: usageNote,
            engineLabel: lastUsedEngineLabel ?? lastUsedEngine.displayName,
            isFavorite: isCurrentFavorite,
            recordID: activeRecordID
        )
        homeSessionCards.insert(card, at: 0)
        if homeSessionCards.count > 20 {
            homeSessionCards.removeLast(homeSessionCards.count - 20)
        }

        clearSource()
        return true
    }

    func toggleFavoriteSessionCard(_ card: HomeSessionCard) {
        guard let idx = homeSessionCards.firstIndex(where: { $0.id == card.id }) else { return }
        let newFavorite = !homeSessionCards[idx].isFavorite
        homeSessionCards[idx].isFavorite = newFavorite

        if let context = modelContext {
            if let recID = card.recordID {
                let descriptor = FetchDescriptor<TranslationRecord>(predicate: #Predicate { $0.id == recID })
                if let existing = try? context.fetch(descriptor).first {
                    existing.isFavorite = newFavorite
                    try? context.save()
                    phrasebookVersion &+= 1
                }
            } else if newFavorite {
                let record = TranslationRecord(
                    sourceText: card.sourceText,
                    translatedText: card.translatedText,
                    pronunciation: card.pronunciation,
                    usageNote: card.usageNote,
                    sourceLanguageCode: card.sourceLanguage.code,
                    targetLanguageCode: card.targetLanguage.code,
                    engine: lastUsedEngine,
                    engineDetail: card.engineLabel,
                    tone: .natural,
                    isFavorite: true
                )
                context.insert(record)
                try? context.save()
                phrasebookVersion &+= 1
            }
        }
        showToast(newFavorite ? "已收藏" : "已取消收藏")
    }

    func loadSessionCardIntoActive(_ card: HomeSessionCard) {
        cancelActiveTranslation(silent: true)
        activeInputSide = .source
        sourceLanguage = card.sourceLanguage
        targetLanguage = card.targetLanguage
        detectedSourceLanguage = nil
        sourceText = card.sourceText
        translatedText = card.translatedText
        pronunciation = card.pronunciation
        usageNote = card.usageNote
        lastUsedEngineLabel = card.engineLabel
        activeRecordID = card.recordID
        isCurrentFavorite = card.isFavorite
        currentFailure = nil
    }

    func removeSessionCard(_ card: HomeSessionCard) {
        homeSessionCards.removeAll { $0.id == card.id }
    }

    var activeModelProfile: ModelProfile? {
        if let id = activeModelProfileID, let match = modelProfiles.first(where: { $0.id == id }) {
            return match
        }
        return modelProfiles.first
    }

    /// Short display label for the currently selected cloud AI model shown on the Settings "模型选择" row.
    var activeModelDisplayName: String {
        guard let channel = effectivePrimaryAIChannel else { return "未配置" }
        switch channel {
        case .chatGPT:
            let slug = chatGPTModelSlug ?? chatGPTAvailableModels.first?.slug ?? "gpt-6.2-sol"
            return chatGPTAvailableModels.first(where: { $0.slug == slug })?.displayName ?? slug
        case .openRouter:
            if let match = openRouterCatalog.first(where: { $0.id == openRouterTextModel }) {
                return match.displayName
            }
            return OpenRouterModelOption.displayName(for: openRouterTextModel)
        case .manualProfile:
            return activeModelProfile?.modelName ?? "未配置"
        }
    }

    func testManualProfileConnection() {
        guard manualConnectionTest != .testing else { return }
        manualConnectionTest = .testing
        Task {
            guard let credential = await self.resolveCredential(for: .manualProfile) else {
                self.manualConnectionTest = .failure("未配置 API 密钥")
                return
            }
            let result = await self.customModelService.testCredential(credential)
            self.manualConnectionTest = result
            if case .failure(let msg) = result {
                self.lastAIErrorSummary = "\(credential.badgeLabel): \(msg)"
            } else if case .success = result {
                self.lastAIErrorSummary = nil
            }
        }
    }

    /// Active cloud AI channel that will be used first (respecting user preference when connected).
    var effectivePrimaryAIChannel: AIProviderChannel? {
        let available = availableAIChannels
        guard !available.isEmpty else { return nil }
        return available.contains(preferredAIChannel) ? preferredAIChannel : available.first
    }

    /// Dynamically resolves the active model's real supported reasoning levels and default level
    /// from provider metadata (`ChatGPTModelOption`, `OpenRouter` capabilities, or known family fallback).
    var activeReasoningCapabilities: (supported: [ReasoningEffort], defaultLevel: ReasoningEffort?) {
        guard let channel = effectivePrimaryAIChannel else {
            return ([], nil)
        }
        return reasoningCapabilities(for: channel)
    }

    var activeSupportedReasoningLevels: [ReasoningEffort] {
        activeReasoningCapabilities.supported
    }

    func reasoningCapabilities(for channel: AIProviderChannel) -> (supported: [ReasoningEffort], defaultLevel: ReasoningEffort?) {
        switch channel {
        case .chatGPT:
            let activeSlug = chatGPTModelSlug ?? chatGPTAvailableModels.first?.slug ?? "gpt-6.2-sol"
            if let match = chatGPTAvailableModels.first(where: { $0.slug == activeSlug }) {
                if !match.supportedReasoningLevels.isEmpty {
                    return (match.supportedReasoningLevels, match.defaultReasoningLevel ?? match.supportedReasoningLevels.first)
                }
                if match.defaultReasoningLevel == nil && !chatGPTAvailableModels.isEmpty {
                    // Fallback to known family levels if server omitted array for this model
                    return ReasoningEffort.inferredLevels(forModelID: activeSlug)
                }
            }
            return ReasoningEffort.inferredLevels(forModelID: activeSlug)

        case .openRouter:
            let modelID = openRouterTextModel
            if let match = openRouterCatalog.first(where: { $0.id == modelID }) {
                guard match.supportsReasoning else { return ([], nil) }
                if !match.supportedReasoningLevels.isEmpty {
                    return (match.supportedReasoningLevels, match.defaultReasoningLevel ?? match.supportedReasoningLevels.first)
                }
            }
            return ReasoningEffort.inferredLevels(forModelID: modelID)

        case .manualProfile:
            guard let profile = activeModelProfile else { return ([], nil) }
            return ReasoningEffort.inferredLevels(forModelID: profile.modelName)
        }
    }

    /// Reconciles `reasoningEffort` whenever the user switches models/channels or refreshes provider metadata.
    func reconcileReasoningEffortWithActiveModel() {
        let caps = activeReasoningCapabilities
        guard !caps.supported.isEmpty else { return }
        if !caps.supported.contains(reasoningEffort) {
            if let def = caps.defaultLevel, caps.supported.contains(def) {
                reasoningEffort = def
            } else if caps.supported.contains(.low) {
                reasoningEffort = .low
            } else if let first = caps.supported.first {
                reasoningEffort = first
            }
        }
    }

    private func resolvedReasoningEffort(for channel: AIProviderChannel) -> ReasoningEffort? {
        let caps = reasoningCapabilities(for: channel)
        guard !caps.supported.isEmpty else { return nil }
        if caps.supported.contains(reasoningEffort) {
            return reasoningEffort
        }
        return caps.defaultLevel ?? caps.supported.first
    }

    private func fastestReasoningEffort(for channel: AIProviderChannel) -> ReasoningEffort? {
        ReasoningEffort.fastest(from: reasoningCapabilities(for: channel).supported)
    }

    var availableAIChannels: [AIProviderChannel] {
        var channels: [AIProviderChannel] = []
        if chatGPTState.isConnected { channels.append(.chatGPT) }
        if openRouterState.isConnected { channels.append(.openRouter) }
        if let profile = activeModelProfile,
           let key = keychain.loadKey(for: profile.id),
           !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            channels.append(.manualProfile)
        }
        return channels
    }

    var effectiveSourceLanguage: TranslationLanguage {
        if sourceLanguage.isAutoDetect {
            return detectedSourceLanguage ?? .chineseSimplified
        }
        return sourceLanguage
    }

    var effectiveKeyboardLocale: Locale? {
        guard autoSwitchKeyboard else { return nil }
        if sourceLanguage.isAutoDetect {
            return detectedSourceLanguage?.locale
        }
        return sourceLanguage.locale
    }

    var effectiveTargetKeyboardLocale: Locale? {
        guard autoSwitchKeyboard else { return nil }
        return targetLanguage.locale
    }

    var sourceHeaderTitle: String {
        if sourceLanguage.isAutoDetect {
            if let detected = detectedSourceLanguage {
                return "自动检测 · \(detected.shortName)"
            }
            return "自动检测"
        }
        return sourceLanguage.displayName
    }

    var keyboardBadgeText: String? {
        guard autoSwitchKeyboard else { return nil }
        if activeInputSide == .target {
            return targetLanguage.keyboardBadgeText
        }
        if sourceLanguage.isAutoDetect {
            return detectedSourceLanguage?.keyboardBadgeText
        }
        return sourceLanguage.keyboardBadgeText
    }

    func effectiveTargetCurrencyCode(for language: TranslationLanguage) -> String {
        preferredTargetCurrencyCode ?? language.defaultCurrencyCode
    }

    // MARK: - OAuth Account Lifecycle

    func reloadOAuthStates() {
        if let tokens = oauthService.loadChatGPTTokens() {
            let isExpired: Bool
            if let exp = tokens.expiresAt, exp < Date(), tokens.refreshToken == nil {
                isExpired = true
            } else {
                isExpired = false
            }
            chatGPTMissingPlanScope = !tokens.hasPlanUsageScope
            chatGPTState = isExpired ? .expired : .connected(subtitle: tokens.email ?? "已登录")
        } else {
            chatGPTMissingPlanScope = false
            chatGPTState = .disconnected
        }

        if let key = oauthService.loadOpenRouterKey(), !key.isEmpty {
            openRouterState = .connected(subtitle: "已登录")
        } else {
            openRouterState = .disconnected
        }
    }

    func signInWithChatGPT(anchor: UIWindow?, forceConsent: Bool = false) async throws {
        chatGPTState = .authenticating
        chatGPTConnectionTest = .idle
        do {
            let tokens = try await oauthService.signInWithChatGPT(anchor: anchor, forceConsent: forceConsent)
            chatGPTMissingPlanScope = !tokens.hasPlanUsageScope
            chatGPTState = .connected(subtitle: tokens.email ?? "已登录")
            AIChannelCooldownStore.shared.clear(channel: .chatGPT)
            preferredAIChannel = .chatGPT
            lastAIErrorSummary = nil
            await refreshChatGPTModels()
            showToast(chatGPTMissingPlanScope ? "已登录，但未授权套餐共享" : "ChatGPT 已登录")
        } catch let error as OAuthError {
            reloadOAuthStates()
            throw error
        } catch {
            reloadOAuthStates()
            throw OAuthError.networkOrExpired(error.localizedDescription)
        }
    }

    func signOutChatGPT() {
        oauthService.signOutChatGPT()
        chatGPTAvailableModels = []
        chatGPTModelSlug = nil
        chatGPTMissingPlanScope = false
        chatGPTConnectionTest = .idle
        reloadOAuthStates()
    }

    func refreshChatGPTModels() async {
        guard !isRefreshingChatGPTModels else { return }
        guard let token = await oauthService.validChatGPTAccessToken() else { return }
        isRefreshingChatGPTModels = true
        let models = await oauthService.fetchChatGPTModels(accessToken: token)
        isRefreshingChatGPTModels = false
        if !models.isEmpty {
            chatGPTAvailableModels = models
            if chatGPTModelSlug == nil || !models.contains(where: { $0.slug == chatGPTModelSlug }) {
                chatGPTModelSlug = models.first?.slug
            }
            reconcileReasoningEffortWithActiveModel()
        }
    }

    func testChatGPTConnection() {
        guard chatGPTConnectionTest != .testing else { return }
        chatGPTConnectionTest = .testing
        AIChannelCooldownStore.shared.clear(channel: .chatGPT)
        Task {
            if chatGPTMissingPlanScope {
                self.chatGPTConnectionTest = .failure("未开启 ChatGPT 套餐共享权限，请重新授权")
                return
            }
            guard let credential = await self.resolveCredential(for: .chatGPT) else {
                self.chatGPTConnectionTest = .failure("登录状态已失效，请重新登录 ChatGPT")
                return
            }
            let result = await self.customModelService.testCredential(credential)
            self.chatGPTConnectionTest = result
            if case .failure(let msg) = result {
                self.lastAIErrorSummary = "ChatGPT: \(msg)"
            } else if case .success = result {
                self.lastAIErrorSummary = nil
            }
        }
    }

    func signInWithOpenRouter(anchor: UIWindow?) async throws {
        openRouterState = .authenticating
        openRouterConnectionTest = .idle
        do {
            _ = try await oauthService.signInWithOpenRouter(anchor: anchor)
            openRouterState = .connected(subtitle: "已登录")
            AIChannelCooldownStore.shared.clear(channel: .openRouter)
            if !chatGPTState.isConnected {
                preferredAIChannel = .openRouter
            }
            lastAIErrorSummary = nil
            await refreshOpenRouterModels()
            showToast("OpenRouter 已登录")
        } catch let error as OAuthError {
            reloadOAuthStates()
            throw error
        } catch {
            reloadOAuthStates()
            throw OAuthError.networkOrExpired(error.localizedDescription)
        }
    }

    func signOutOpenRouter() {
        oauthService.signOutOpenRouter()
        openRouterConnectionTest = .idle
        reloadOAuthStates()
    }

    func refreshOpenRouterModels() async {
        guard !isRefreshingOpenRouterModels else { return }
        isRefreshingOpenRouterModels = true
        let fetched = await modelCatalogService.fetchOpenRouterModels()
        isRefreshingOpenRouterModels = false
        if !fetched.isEmpty {
            openRouterCatalog = fetched
            reconcileReasoningEffortWithActiveModel()
        }
    }

    func testOpenRouterConnection() {
        guard openRouterConnectionTest != .testing else { return }
        openRouterConnectionTest = .testing
        AIChannelCooldownStore.shared.clear(channel: .openRouter)
        Task {
            guard let credential = await self.resolveCredential(for: .openRouter) else {
                self.openRouterConnectionTest = .failure("未登录 OpenRouter")
                return
            }
            let result = await self.customModelService.testCredential(credential)
            self.openRouterConnectionTest = result
            if case .failure(let msg) = result {
                self.lastAIErrorSummary = "OpenRouter: \(msg)"
            } else if case .success = result {
                self.lastAIErrorSummary = nil
            }
        }
    }

    func resolveCredential(for channel: AIProviderChannel) async -> ResolvedAICredential? {
        switch channel {
        case .chatGPT:
            if let tokens = oauthService.loadChatGPTTokens(), !tokens.hasPlanUsageScope {
                chatGPTMissingPlanScope = true
                lastAIErrorSummary = "ChatGPT 未开启套餐共享权限"
                return nil
            }
            if let token = await oauthService.validChatGPTAccessToken() {
                var modelSlug = chatGPTModelSlug
                if modelSlug == nil || chatGPTAvailableModels.isEmpty {
                    let models = await oauthService.fetchChatGPTModels(accessToken: token)
                    if !models.isEmpty {
                        chatGPTAvailableModels = models
                        if modelSlug == nil || !models.contains(where: { $0.slug == modelSlug }) {
                            modelSlug = models.first?.slug
                            chatGPTModelSlug = modelSlug
                        }
                    }
                }
                let resolvedModel = modelSlug ?? "gpt-6.2-sol"
                return ResolvedAICredential(
                    channel: .chatGPT,
                    badgeLabel: "ChatGPT",
                    transport: .openAIResponsesAPI,
                    bearerToken: token,
                    textModel: resolvedModel,
                    visionModel: resolvedModel,
                    reasoningEffort: resolvedReasoningEffort(for: .chatGPT),
                    fastestReasoningEffort: fastestReasoningEffort(for: .chatGPT),
                    extraHeaders: [:]
                )
            } else if oauthService.loadChatGPTTokens() != nil {
                chatGPTState = .expired
                lastAIErrorSummary = "ChatGPT 登录已过期"
            }
            return nil

        case .openRouter:
            if let key = oauthService.loadOpenRouterKey(), !key.isEmpty {
                return ResolvedAICredential(
                    channel: .openRouter,
                    badgeLabel: "OpenRouter",
                    transport: .openAIChatCompletions(baseURL: "https://openrouter.ai/api/v1"),
                    bearerToken: key,
                    textModel: openRouterTextModel,
                    visionModel: openRouterVisionModel,
                    reasoningEffort: resolvedReasoningEffort(for: .openRouter),
                    fastestReasoningEffort: fastestReasoningEffort(for: .openRouter),
                    extraHeaders: [
                        "HTTP-Referer": "https://terso.airhost.site",
                        "X-Title": "Terso",
                    ]
                )
            }
            return nil

        case .manualProfile:
            if let profile = activeModelProfile,
               let key = keychain.loadKey(for: profile.id),
               !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return ResolvedAICredential(
                    channel: .manualProfile,
                    badgeLabel: profile.badgeText,
                    transport: .openAIChatCompletions(baseURL: profile.baseURL),
                    bearerToken: key,
                    textModel: profile.modelName,
                    visionModel: profile.effectiveVisionModelName,
                    reasoningEffort: resolvedReasoningEffort(for: .manualProfile),
                    fastestReasoningEffort: fastestReasoningEffort(for: .manualProfile),
                    extraHeaders: [:]
                )
            }
            return nil
        }
    }

    /// Resolves all ready cloud AI credentials in priority order (demoting any cooling-down channels to the back)
    /// so failure/quota-limit/timeout on the first channel automatically cascades to the next healthy channel.
    func resolveOrderedAICredentials() async -> [ResolvedAICredential] {
        let orderedChannels: [AIProviderChannel] = {
            var list = [preferredAIChannel]
            for ch in AIProviderChannel.allCases where !list.contains(ch) {
                list.append(ch)
            }
            return list
        }()

        var results: [ResolvedAICredential] = []
        for channel in orderedChannels {
            switch channel {
            case .chatGPT, .openRouter:
                if let resolved = await resolveCredential(for: channel) {
                    results.append(resolved)
                }
            case .manualProfile:
                var orderedProfiles: [ModelProfile] = []
                if let active = activeModelProfile {
                    orderedProfiles.append(active)
                }
                for profile in modelProfiles where !orderedProfiles.contains(where: { $0.id == profile.id }) {
                    orderedProfiles.append(profile)
                }
                for profile in orderedProfiles {
                    if let key = keychain.loadKey(for: profile.id),
                       !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let caps = ReasoningEffort.inferredLevels(forModelID: profile.modelName)
                        let effort: ReasoningEffort? = caps.supported.isEmpty
                            ? nil
                            : (caps.supported.contains(reasoningEffort) ? reasoningEffort : (caps.defaultLevel ?? caps.supported.first))
                        let fastest = ReasoningEffort.fastest(from: caps.supported)
                        results.append(ResolvedAICredential(
                            channel: .manualProfile,
                            badgeLabel: profile.badgeText,
                            transport: .openAIChatCompletions(baseURL: profile.baseURL),
                            bearerToken: key,
                            textModel: profile.modelName,
                            visionModel: profile.effectiveVisionModelName,
                            reasoningEffort: effort,
                            fastestReasoningEffort: fastest,
                            extraHeaders: [:]
                        ))
                    }
                }
            }
        }
        return AIChannelCooldownStore.shared.prioritize(results)
    }

    /// Resolves the highest-priority ready cloud AI credential according to user preference.
    func resolveActiveAICredential() async -> ResolvedAICredential? {
        await resolveOrderedAICredentials().first
    }

    // MARK: - Exchange Rates

    func refreshExchangeRatesIfNeeded(force: Bool = false) {
        if !force, let cached = exchangeRates, Date().timeIntervalSince(cached.updatedAt) < 12 * 3600 {
            return
        }
        guard !isRefreshingRates else { return }
        isRefreshingRates = true
        Task {
            let fresh = await exchangeRateService.fetchLatestRates()
            self.isRefreshingRates = false
            if let fresh {
                self.exchangeRates = fresh
                self.isUsingOfflineRates = false
                if let encoded = try? JSONEncoder().encode(fresh) {
                    self.defaults.set(encoded, forKey: Keys.cachedExchangeRates)
                }
            } else if self.exchangeRates != nil {
                self.isUsingOfflineRates = true
            }
        }
    }

    // MARK: - Availability

    func refreshAppleIntelligenceAvailability() {
        appleIntelligenceAvailability = appleIntelligenceService.currentAvailability()
    }

    // MARK: - Language Actions

    func selectSourceLanguage(_ language: TranslationLanguage) {
        if !language.isAutoDetect && language == targetLanguage {
            let fallback: TranslationLanguage = language == .english ? .chineseSimplified : .english
            targetLanguage = sourceLanguage.isAutoDetect ? fallback : sourceLanguage
        }
        sourceLanguage = language
        if !language.isAutoDetect {
            detectedSourceLanguage = nil
        }
        activeInputSide = .source
        flashKeyboardBadgeIfNeeded()
        if !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            triggerTranslation(immediate: true)
        }
    }

    func selectTargetLanguage(_ language: TranslationLanguage) {
        if !sourceLanguage.isAutoDetect && language == sourceLanguage {
            sourceLanguage = targetLanguage
        }
        targetLanguage = language
        flashKeyboardBadgeIfNeeded()
        if activeInputSide == .source {
            if !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                triggerTranslation(immediate: true)
            }
        } else {
            if !translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                triggerTranslation(immediate: true)
            }
        }
    }

    func swapLanguages() {
        let currentSource = sourceLanguage.isAutoDetect ? (detectedSourceLanguage ?? .chineseSimplified) : sourceLanguage
        let currentTarget = targetLanguage
        sourceLanguage = currentTarget
        targetLanguage = currentSource
        detectedSourceLanguage = nil

        let oldSource = sourceText
        let oldTranslated = translatedText
        if !oldTranslated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sourceText = oldTranslated
            translatedText = oldSource
            activeInputSide = .source
            pronunciation = nil
            usageNote = nil
            flashKeyboardBadgeIfNeeded()
            triggerTranslation(immediate: true)
        } else {
            flashKeyboardBadgeIfNeeded()
        }
    }

    func swapCameraLanguages() {
        let currentSource = cameraSourceLanguage.isAutoDetect ? .english : cameraSourceLanguage
        let currentTarget = cameraTargetLanguage
        cameraSourceLanguage = currentTarget
        cameraTargetLanguage = currentSource
    }

    func flashKeyboardBadgeIfNeeded() {
        keyboardToastTask?.cancel()
        guard let badge = keyboardBadgeText else {
            keyboardToastText = nil
            return
        }
        keyboardToastText = badge
        keyboardToastTask = Task {
            try? await Task.sleep(for: .seconds(2.0))
            if !Task.isCancelled {
                keyboardToastText = nil
            }
        }
    }

    // MARK: - Bidirectional Text Input

    func handleSourceTextChanged(_ newText: String) {
        activeInputSide = .source
        sourceText = newText
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            resetTranslationResult()
            return
        }
        if sourceLanguage.isAutoDetect {
            detectedSourceLanguage = TranslationLanguage.detect(in: trimmed)
        }
        triggerTranslation(immediate: false)
    }

    func handleTargetTextChanged(_ newText: String) {
        activeInputSide = .target
        translatedText = newText
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            cancelActiveTranslation(silent: true)
            sourceText = ""
            pronunciation = nil
            usageNote = nil
            currentFailure = nil
            lastUsedEngineLabel = nil
            activeRecordID = nil
            isCurrentFavorite = false
            isUsingDebugFixtureOutput = false
            return
        }
        triggerTranslation(immediate: false)
    }

    private func resetTranslationResult() {
        cancelActiveTranslation(silent: true)
        translatedText = ""
        pronunciation = nil
        usageNote = nil
        isUsageNoteExpanded = false
        currentFailure = nil
        lastUsedEngineLabel = nil
        detectedSourceLanguage = nil
        activeRecordID = nil
        isCurrentFavorite = false
        isUsingDebugFixtureOutput = false
    }

    func clearSource() {
        sourceText = ""
        resetTranslationResult()
    }

    func pasteSource(_ pasted: String) {
        guard !pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showToast("剪贴板为空")
            return
        }
        handleSourceTextChanged(pasted)
    }

    func copyTranslation() {
        let text = activeOutputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        UIPasteboard.general.string = text
        showToast("已复制")
        AccessibilityNotification.Announcement("已复制").post()
    }

    var activeOutputText: String {
        activeInputSide == .source ? translatedText : sourceText
    }

    var activeOutputLanguage: TranslationLanguage {
        activeInputSide == .source ? targetLanguage : effectiveSourceLanguage
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        toastMessage = message
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled {
                toastMessage = nil
            }
        }
    }

    // MARK: - 3-Engine Auto-Routing Cascade (AI -> Apple Intelligence -> System Translation)

    func cancelActiveTranslation(silent: Bool = true) {
        debounceTask?.cancel()
        debounceTask = nil
        activeTranslationTask?.cancel()
        activeTranslationTask = nil
        pendingSystemRequestID = nil
        pendingSystemText = nil
        if let cont = pendingSystemContinuation {
            pendingSystemContinuation = nil
            cont.resume(returning: nil)
        }
        activeRequestID = UUID()
        isTranslating = false
    }

    func triggerTranslation(immediate: Bool) {
        let direction = activeInputSide
        let raw = direction == .source ? sourceText : translatedText
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        // Invalidate the previous result before the debounce delay, even if cancelled.
        cancelActiveTranslation()
        let requestID = activeRequestID
        activeRecordID = nil
        isCurrentFavorite = false
        currentFailure = nil
        isTranslating = true
        isUsingDebugFixtureOutput = false
        pronunciation = nil
        usageNote = nil
        isUsageNoteExpanded = false
        lastUsedEngineLabel = nil
        if direction == .source {
            translatedText = ""
        } else {
            sourceText = ""
        }

        if immediate {
            startAutoRoutedTranslation(text: text, direction: direction, requestID: requestID)
        } else {
            debounceTask = Task {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled, self.activeRequestID == requestID else { return }
                self.startAutoRoutedTranslation(text: text, direction: direction, requestID: requestID)
            }
        }
    }

    private func startAutoRoutedTranslation(text: String, direction: InputSide, requestID: UUID) {
        let src = direction == .source ? sourceLanguage : targetLanguage
        let dst = direction == .source ? targetLanguage : effectiveSourceLanguage
        let includeNote = includeUsageNote
        let aiTimeout = aiTimeoutSeconds
        let appleTimeout = appleTimeoutSeconds
        let order = engineOrder
        let cloudSystemPrompt = renderedPrompt(for: .cloudAI, source: src, targetLanguage: dst, includeUsageNote: includeNote)
        let appleSystemPrompt = renderedPrompt(for: .appleIntelligence, source: src, targetLanguage: dst, includeUsageNote: false)

        activeTranslationTask = Task {
            @MainActor final class DraftRelay {
                var localDraftText: String?
                var receivedPrimaryFirstChunk = false
                var localDraftTask: Task<Void, Never>?
            }
            let relay = DraftRelay()
            defer { relay.localDraftTask?.cancel() }

            // Dual-track "instant draft + cloud polish" when Cloud AI leads and an offline pack is installed:
            // if Cloud AI takes > 120ms to emit its first token, immediately display the local translation
            // while keeping `isTranslating = true`, then seamlessly upgrade when Cloud AI arrives.
            if order.first == .customModel {
                let clock = ContinuousClock()
                let startedAt = clock.now
                relay.localDraftTask = Task { @MainActor in
                    guard let draft = await LocalTranslationBridge.fastInstalledTranslate(
                        text: text,
                        source: src,
                        target: dst
                    ) else { return }
                    guard !Task.isCancelled, self.activeRequestID == requestID else { return }
                    relay.localDraftText = draft
                    let elapsed = clock.now - startedAt
                    let threshold = Duration.milliseconds(120)
                    if elapsed < threshold {
                        try? await Task.sleep(for: threshold - elapsed)
                    }
                    guard !Task.isCancelled,
                          self.activeRequestID == requestID,
                          !relay.receivedPrimaryFirstChunk
                    else { return }
                    if direction == .source {
                        self.translatedText = draft
                    } else {
                        self.sourceText = draft
                    }
                    self.lastUsedEngine = .systemTranslation
                    self.lastUsedEngineLabel = "系统翻译"
                }
            }

            for engine in order {
                guard !Task.isCancelled, self.activeRequestID == requestID else { return }

                switch engine {
                case .customModel:
                    let credentials = await resolveOrderedAICredentials()
                    for credential in credentials {
                        guard !Task.isCancelled, self.activeRequestID == requestID else { return }
                        let succeeded = await runStreamWithFirstChunkTimeout(
                            timeoutSeconds: aiTimeout,
                            requestID: requestID,
                            direction: direction,
                            engine: .customModel,
                            engineLabel: credential.badgeLabel,
                            source: src,
                            target: dst,
                            sourceText: text,
                            onFirstChunk: {
                                relay.receivedPrimaryFirstChunk = true
                                relay.localDraftTask?.cancel()
                            },
                            streamProvider: {
                                self.customModelService.streamTranslate(
                                    text: text,
                                    source: src,
                                    target: dst,
                                    includeUsageNote: includeNote,
                                    customSystemPrompt: cloudSystemPrompt,
                                    credential: credential
                                )
                            }
                        )
                        if succeeded || Task.isCancelled || self.activeRequestID != requestID {
                            return
                        }
                    }

                case .appleIntelligence:
                    refreshAppleIntelligenceAvailability()
                    #if DEBUG
                    let fixtureOn = debugFixtureEnabled
                    #else
                    let fixtureOn = false
                    #endif
                    if fixtureOn || appleIntelligenceAvailability.isAvailable {
                        let succeeded = await runStreamWithFirstChunkTimeout(
                            timeoutSeconds: appleTimeout,
                            requestID: requestID,
                            direction: direction,
                            engine: .appleIntelligence,
                            engineLabel: "Apple 智能",
                            source: src,
                            target: dst,
                            sourceText: text,
                            onFirstChunk: {
                                relay.receivedPrimaryFirstChunk = true
                                relay.localDraftTask?.cancel()
                            },
                            streamProvider: {
                                self.appleIntelligenceService.streamTranslate(
                                    text: text,
                                    source: src,
                                    target: dst,
                                    customInstructions: appleSystemPrompt,
                                    debugFixtureEnabled: fixtureOn
                                )
                            }
                        )
                        if succeeded || Task.isCancelled || self.activeRequestID != requestID {
                            return
                        }
                    }

                case .systemTranslation:
                    relay.localDraftTask?.cancel()
                    let systemResult: String?
                    if let cachedDraft = relay.localDraftText, !cachedDraft.isEmpty {
                        systemResult = cachedDraft
                    } else if let directFast = await LocalTranslationBridge.fastInstalledTranslate(
                        text: text,
                        source: src,
                        target: dst
                    ), !directFast.isEmpty {
                        systemResult = directFast
                    } else {
                        systemResult = await runSystemTranslationAsync(
                            text: text,
                            source: src,
                            target: dst,
                            direction: direction,
                            requestID: requestID
                        )
                    }
                    if let result = systemResult {
                        guard !Task.isCancelled, self.activeRequestID == requestID else { return }
                        if direction == .source {
                            self.translatedText = result
                        } else {
                            self.sourceText = result
                        }
                        self.pronunciation = nil
                        self.usageNote = nil
                        self.isTranslating = false
                        self.currentFailure = nil
                        self.lastUsedEngine = .systemTranslation
                        self.lastUsedEngineLabel = "系统翻译"
                        self.persistRecord(
                            sourceText: text,
                            output: TranslationOutput(translatedText: result),
                            source: src.isAutoDetect ? (self.detectedSourceLanguage ?? .chineseSimplified) : src,
                            target: dst,
                            engine: .systemTranslation,
                            engineDetail: "系统翻译"
                        )
                        return
                    }
                }
            }

            guard !Task.isCancelled, self.activeRequestID == requestID else { return }
            if let fallbackDraft = relay.localDraftText, !fallbackDraft.isEmpty {
                if direction == .source {
                    self.translatedText = fallbackDraft
                } else {
                    self.sourceText = fallbackDraft
                }
                self.isTranslating = false
                self.currentFailure = nil
                self.lastUsedEngine = .systemTranslation
                self.lastUsedEngineLabel = "系统翻译"
                self.persistRecord(
                    sourceText: text,
                    output: TranslationOutput(translatedText: fallbackDraft),
                    source: src.isAutoDetect ? (self.detectedSourceLanguage ?? .chineseSimplified) : src,
                    target: dst,
                    engine: .systemTranslation,
                    engineDetail: "系统翻译"
                )
                return
            }
            self.isTranslating = false
            self.currentFailure = .systemTranslationUnavailable("暂不可译")
        }
    }

    /// Streams from an engine while enforcing a strict first-token timeout.
    /// Returns `true` if a complete output was produced, or `false` if it timed out / errored before first token
    /// (allowing silent immediate fallback to the next engine).
    private func runStreamWithFirstChunkTimeout(
        timeoutSeconds: Double,
        requestID: UUID,
        direction: InputSide,
        engine: TranslationEngine,
        engineLabel: String,
        source: TranslationLanguage,
        target: TranslationLanguage,
        sourceText: String,
        onFirstChunk: (@MainActor () -> Void)? = nil,
        streamProvider: () -> AsyncThrowingStream<TranslationOutput, Error>
    ) async -> Bool {
        let stream = streamProvider()
        var receivedFirstChunk = false
        var latestOutput: TranslationOutput?

        let streamTask = Task { () throws -> TranslationOutput? in
            for try await partial in stream {
                try Task.checkCancellation()
                await MainActor.run {
                    guard self.activeRequestID == requestID else { return }
                    if !receivedFirstChunk {
                        receivedFirstChunk = true
                        onFirstChunk?()
                    }
                    latestOutput = partial
                    if direction == .source {
                        self.translatedText = partial.translatedText
                    } else {
                        self.sourceText = partial.translatedText
                    }
                    self.pronunciation = partial.pronunciation
                    self.usageNote = partial.usageNote
                    self.isUsingDebugFixtureOutput = partial.isDebugFixture
                    self.lastUsedEngine = engine
                    self.lastUsedEngineLabel = engineLabel
                }
            }
            return latestOutput
        }

        var timedOut = false
        let watchdogTask = Task {
            try? await Task.sleep(for: .milliseconds(Int(timeoutSeconds * 1000)))
            let shouldTimeout = await MainActor.run { !receivedFirstChunk && !Task.isCancelled }
            if shouldTimeout {
                await MainActor.run { timedOut = true }
                streamTask.cancel()
            }
        }

        do {
            let finalOutput = try await streamTask.value
            watchdogTask.cancel()
            guard activeRequestID == requestID, !Task.isCancelled else { return true }
            if let finalOutput, !finalOutput.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                isTranslating = false
                lastUsedEngine = engine
                lastUsedEngineLabel = engineLabel
                if engine == .customModel {
                    lastAIErrorSummary = nil
                }
                persistRecord(
                    sourceText: sourceText,
                    output: finalOutput,
                    source: source.isAutoDetect ? (detectedSourceLanguage ?? .chineseSimplified) : source,
                    target: target,
                    engine: engine,
                    engineDetail: engineLabel
                )
                return true
            }
            if engine == .customModel {
                lastAIErrorSummary = timedOut ? "\(engineLabel) 超时（>\(String(format: "%.1f", timeoutSeconds)) 秒）" : "\(engineLabel) 返回为空"
            }
            return false
        } catch {
            watchdogTask.cancel()
            if engine == .customModel {
                if timedOut {
                    lastAIErrorSummary = "\(engineLabel) 超时（>\(String(format: "%.1f", timeoutSeconds)) 秒）"
                } else {
                    let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    lastAIErrorSummary = "\(engineLabel): \(detail)"
                }
            }
            if let partial = latestOutput, !partial.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if activeRequestID == requestID {
                    isTranslating = false
                }
                return true
            }
            return false
        }
    }

    private func runSystemTranslationAsync(
        text: String,
        source: TranslationLanguage,
        target: TranslationLanguage,
        direction: InputSide,
        requestID: UUID
    ) async -> String? {
        if let prev = pendingSystemContinuation {
            pendingSystemContinuation = nil
            prev.resume(returning: nil)
        }
        return await withCheckedContinuation { continuation in
            pendingSystemContinuation = continuation
            dispatchSystemTranslation(
                text: text,
                source: source,
                target: target,
                direction: direction,
                requestID: requestID,
                conversationTurnID: nil
            )
        }
    }

    private func dispatchSystemTranslation(
        text: String,
        source: TranslationLanguage,
        target: TranslationLanguage,
        direction: InputSide,
        requestID: UUID,
        conversationTurnID: UUID?
    ) {
        pendingSystemRequestID = requestID
        pendingSystemText = text
        pendingSystemConversationTurnID = conversationTurnID
        pendingSystemDirection = direction

        let srcLang = source.isAutoDetect ? nil : source.localeLanguage
        let dstLang = target.localeLanguage
        if systemTranslationConfiguration == nil {
            systemTranslationConfiguration = TranslationSession.Configuration(source: srcLang, target: dstLang)
        } else {
            systemTranslationConfiguration?.source = srcLang
            systemTranslationConfiguration?.target = dstLang
            systemTranslationConfiguration?.invalidate()
        }
    }

    struct SystemTranslationJob: Sendable {
        let requestID: UUID
        let text: String
        let conversationTurnID: UUID?
        let direction: InputSide
    }

    func takePendingSystemTranslationJob() -> SystemTranslationJob? {
        guard let requestID = pendingSystemRequestID,
              let text = pendingSystemText
        else { return nil }
        pendingSystemRequestID = nil
        pendingSystemText = nil
        let turnID = pendingSystemConversationTurnID
        pendingSystemConversationTurnID = nil
        return SystemTranslationJob(
            requestID: requestID,
            text: text,
            conversationTurnID: turnID,
            direction: pendingSystemDirection
        )
    }

    func completeSystemTranslation(job: SystemTranslationJob, targetText: String) {
        if let cont = pendingSystemContinuation, job.conversationTurnID == nil {
            pendingSystemContinuation = nil
            cont.resume(returning: targetText)
            return
        }
        if let turnID = job.conversationTurnID {
            if let index = conversationTurns.firstIndex(where: { $0.id == turnID }) {
                conversationTurns[index].translatedText = targetText
                conversationTurns[index].isStreaming = false
                if autoSpeakConversation {
                    let dst = TranslationLanguage.language(forCode: conversationTurns[index].targetLanguageCode)
                    speechSynthesizer.speak(targetText, language: dst, identifier: turnID.uuidString)
                }
            }
            return
        }

        guard activeRequestID == job.requestID else { return }
        if job.direction == .source {
            translatedText = targetText
        } else {
            sourceText = targetText
        }
        pronunciation = nil
        usageNote = nil
        isTranslating = false
        currentFailure = nil
        lastUsedEngine = .systemTranslation
        lastUsedEngineLabel = "系统翻译"

        let src = job.direction == .source ? effectiveSourceLanguage : targetLanguage
        let dst = job.direction == .source ? targetLanguage : effectiveSourceLanguage
        persistRecord(
            sourceText: job.text,
            output: TranslationOutput(translatedText: targetText),
            source: src,
            target: dst,
            engine: .systemTranslation,
            engineDetail: "系统翻译"
        )
    }

    func failSystemTranslation(job: SystemTranslationJob) {
        if let cont = pendingSystemContinuation, job.conversationTurnID == nil {
            pendingSystemContinuation = nil
            cont.resume(returning: nil)
            return
        }
        if let turnID = job.conversationTurnID {
            if let index = conversationTurns.firstIndex(where: { $0.id == turnID }) {
                conversationTurns[index].translatedText = "暂不可译"
                conversationTurns[index].isStreaming = false
            }
            return
        }
        guard activeRequestID == job.requestID else { return }
        isTranslating = false
        currentFailure = .systemTranslationUnavailable("暂不可译")
    }

    // MARK: - Live Camera Batch System Translation (Zero Cloud Quota)

    func translateCameraTexts(
        _ texts: [String],
        source: TranslationLanguage,
        target: TranslationLanguage
    ) async -> [String]? {
        guard !texts.isEmpty else { return [] }
        #if DEBUG
        if debugFixtureEnabled {
            return texts.map { "[\(target.shortName)] \($0)" }
        }
        #endif

        // Cancel any previous unfinished batch request cleanly.
        if let prev = pendingCameraBatchContinuation {
            pendingCameraBatchContinuation = nil
            pendingCameraBatchTexts = nil
            prev.resume(returning: nil)
        }

        return await withCheckedContinuation { continuation in
            pendingCameraBatchTexts = texts
            pendingCameraBatchContinuation = continuation

            let srcLang = source.isAutoDetect ? nil : source.localeLanguage
            let dstLang = target.localeLanguage
            if cameraSystemTranslationConfiguration == nil {
                cameraSystemTranslationConfiguration = TranslationSession.Configuration(source: srcLang, target: dstLang)
            } else {
                cameraSystemTranslationConfiguration?.source = srcLang
                cameraSystemTranslationConfiguration?.target = dstLang
                cameraSystemTranslationConfiguration?.invalidate()
            }
        }
    }

    func takePendingCameraBatchTexts() -> [String]? {
        let texts = pendingCameraBatchTexts
        pendingCameraBatchTexts = nil
        return texts
    }

    func completeCameraBatchTranslation(_ results: [String]?) {
        let cont = pendingCameraBatchContinuation
        pendingCameraBatchContinuation = nil
        cont?.resume(returning: results)
    }

    // MARK: - Conversation Actions (Tab 3)

    func submitConversationText(_ rawText: String, from side: ConversationTurn.SpeakerSide) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        let src = side == .top ? topLanguage : bottomLanguage
        let dst = side == .top ? bottomLanguage : topLanguage
        let turn = ConversationTurn(
            side: side,
            sourceLanguageCode: src.code,
            targetLanguageCode: dst.code,
            sourceText: text,
            translatedText: "",
            isStreaming: true
        )
        conversationTurns.append(turn)
        let turnID = turn.id
        conversationFallbackBanner = nil

        let order = engineOrder
        let cloudSystemPrompt = renderedPrompt(for: .cloudAI, source: src, targetLanguage: dst, includeUsageNote: false)
        let appleSystemPrompt = renderedPrompt(for: .appleIntelligence, source: src, targetLanguage: dst, includeUsageNote: false)

        Task {
            @MainActor final class ConversationDraftRelay {
                var localDraftText: String?
                var receivedPrimaryFirstChunk = false
                var localDraftTask: Task<Void, Never>?
            }
            let relay = ConversationDraftRelay()
            defer { relay.localDraftTask?.cancel() }

            // 300ms local instant-draft fallback while Cloud AI streams spoken conversation.
            if order.first == .customModel {
                let clock = ContinuousClock()
                let startedAt = clock.now
                relay.localDraftTask = Task { @MainActor in
                    guard let draft = await LocalTranslationBridge.fastInstalledTranslate(
                        text: text,
                        source: src,
                        target: dst
                    ) else { return }
                    guard !Task.isCancelled else { return }
                    relay.localDraftText = draft
                    let elapsed = clock.now - startedAt
                    let threshold = Duration.milliseconds(300)
                    if elapsed < threshold {
                        try? await Task.sleep(for: threshold - elapsed)
                    }
                    guard !Task.isCancelled, !relay.receivedPrimaryFirstChunk else { return }
                    if let idx = self.conversationTurns.firstIndex(where: { $0.id == turnID }),
                       self.conversationTurns[idx].translatedText.isEmpty {
                        self.conversationTurns[idx].translatedText = draft
                    }
                }
            }

            for engine in order {
                switch engine {
                case .customModel:
                    let credentials = await resolveOrderedAICredentials()
                    for credential in credentials {
                        // Lock live speech conversation to the model's fastest supported reasoning tier + 2.5s TTFT watchdog.
                        let fastCredential = ResolvedAICredential(
                            channel: credential.channel,
                            badgeLabel: credential.badgeLabel,
                            transport: credential.transport,
                            bearerToken: credential.bearerToken,
                            textModel: credential.textModel,
                            visionModel: credential.visionModel,
                            reasoningEffort: credential.fastestReasoningEffort,
                            fastestReasoningEffort: credential.fastestReasoningEffort,
                            extraHeaders: credential.extraHeaders
                        )
                        if let finalResult = await runConversationStreamWithFirstChunkTimeout(
                            timeoutSeconds: 2.5,
                            turnID: turnID,
                            onFirstChunk: {
                                relay.receivedPrimaryFirstChunk = true
                                relay.localDraftTask?.cancel()
                            },
                            streamProvider: {
                                self.customModelService.streamTranslate(
                                    text: text,
                                    source: src,
                                    target: dst,
                                    includeUsageNote: false,
                                    customSystemPrompt: cloudSystemPrompt,
                                    credential: fastCredential
                                )
                            }
                        ) {
                            if let idx = self.conversationTurns.firstIndex(where: { $0.id == turnID }) {
                                self.conversationTurns[idx].translatedText = finalResult
                                self.conversationTurns[idx].isStreaming = false
                            }
                            self.persistRecord(
                                sourceText: text,
                                output: TranslationOutput(translatedText: finalResult),
                                source: src,
                                target: dst,
                                engine: .customModel,
                                engineDetail: credential.badgeLabel
                            )
                            if self.autoSpeakConversation {
                                self.speechSynthesizer.speak(finalResult, language: dst, identifier: turnID.uuidString)
                            }
                            return
                        }
                    }

                case .appleIntelligence:
                    refreshAppleIntelligenceAvailability()
                    #if DEBUG
                    let fixtureOn = debugFixtureEnabled
                    #else
                    let fixtureOn = false
                    #endif
                    if fixtureOn || appleIntelligenceAvailability.isAvailable {
                        if let finalResult = await runConversationStreamWithFirstChunkTimeout(
                            timeoutSeconds: appleTimeoutSeconds,
                            turnID: turnID,
                            onFirstChunk: {
                                relay.receivedPrimaryFirstChunk = true
                                relay.localDraftTask?.cancel()
                            },
                            streamProvider: {
                                self.appleIntelligenceService.streamTranslate(
                                    text: text,
                                    source: src,
                                    target: dst,
                                    customInstructions: appleSystemPrompt,
                                    debugFixtureEnabled: fixtureOn
                                )
                            }
                        ) {
                            if let idx = self.conversationTurns.firstIndex(where: { $0.id == turnID }) {
                                self.conversationTurns[idx].translatedText = finalResult
                                self.conversationTurns[idx].isStreaming = false
                            }
                            self.persistRecord(
                                sourceText: text,
                                output: TranslationOutput(translatedText: finalResult, isDebugFixture: fixtureOn),
                                source: src,
                                target: dst,
                                engine: .appleIntelligence,
                                engineDetail: "Apple 智能"
                            )
                            if self.autoSpeakConversation {
                                self.speechSynthesizer.speak(finalResult, language: dst, identifier: turnID.uuidString)
                            }
                            return
                        }
                    }

                case .systemTranslation:
                    relay.localDraftTask?.cancel()
                    let directOrBridgeResult: String?
                    if let cachedDraft = relay.localDraftText, !cachedDraft.isEmpty {
                        directOrBridgeResult = cachedDraft
                    } else if let directFast = await LocalTranslationBridge.fastInstalledTranslate(
                        text: text,
                        source: src,
                        target: dst
                    ), !directFast.isEmpty {
                        directOrBridgeResult = directFast
                    } else {
                        directOrBridgeResult = await runSystemTranslationAsync(
                            text: text,
                            source: src,
                            target: dst,
                            direction: .source,
                            requestID: UUID()
                        )
                    }
                    if let result = directOrBridgeResult, !result.isEmpty {
                        if let idx = self.conversationTurns.firstIndex(where: { $0.id == turnID }) {
                            self.conversationTurns[idx].translatedText = result
                            self.conversationTurns[idx].isStreaming = false
                        }
                        self.persistRecord(
                            sourceText: text,
                            output: TranslationOutput(translatedText: result),
                            source: src,
                            target: dst,
                            engine: .systemTranslation,
                            engineDetail: "系统翻译"
                        )
                        if self.autoSpeakConversation {
                            self.speechSynthesizer.speak(result, language: dst, identifier: turnID.uuidString)
                        }
                        return
                    }
                }
            }

            if let fallbackDraft = relay.localDraftText, !fallbackDraft.isEmpty {
                if let idx = self.conversationTurns.firstIndex(where: { $0.id == turnID }) {
                    self.conversationTurns[idx].translatedText = fallbackDraft
                    self.conversationTurns[idx].isStreaming = false
                }
                self.persistRecord(
                    sourceText: text,
                    output: TranslationOutput(translatedText: fallbackDraft),
                    source: src,
                    target: dst,
                    engine: .systemTranslation,
                    engineDetail: "系统翻译"
                )
                if self.autoSpeakConversation {
                    self.speechSynthesizer.speak(fallbackDraft, language: dst, identifier: turnID.uuidString)
                }
                return
            }

            if let idx = self.conversationTurns.firstIndex(where: { $0.id == turnID }) {
                self.conversationTurns[idx].translatedText = "暂不可译"
                self.conversationTurns[idx].isStreaming = false
            }
        }
    }

    /// Streams a conversation turn while enforcing a strict first-token timeout so stalled channels fail over cleanly.
    private func runConversationStreamWithFirstChunkTimeout(
        timeoutSeconds: Double,
        turnID: UUID,
        onFirstChunk: (@MainActor () -> Void)? = nil,
        streamProvider: () -> AsyncThrowingStream<TranslationOutput, Error>
    ) async -> String? {
        let stream = streamProvider()
        var receivedFirstChunk = false
        var latestText = ""

        let streamTask = Task { () throws -> String in
            for try await partial in stream {
                try Task.checkCancellation()
                let text = partial.translatedText
                await MainActor.run {
                    if !receivedFirstChunk, !text.isEmpty {
                        receivedFirstChunk = true
                        onFirstChunk?()
                    }
                    latestText = text
                    if let idx = self.conversationTurns.firstIndex(where: { $0.id == turnID }) {
                        self.conversationTurns[idx].translatedText = text
                    }
                }
            }
            return await MainActor.run { latestText }
        }

        let watchdogTask = Task {
            try? await Task.sleep(for: .milliseconds(Int(timeoutSeconds * 1000)))
            let shouldCancel = await MainActor.run { !receivedFirstChunk && !Task.isCancelled }
            if shouldCancel {
                streamTask.cancel()
            }
        }

        do {
            let result = try await streamTask.value
            watchdogTask.cancel()
            let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        } catch {
            watchdogTask.cancel()
            let partial = latestText.trimmingCharacters(in: .whitespacesAndNewlines)
            return partial.isEmpty ? nil : partial
        }
    }

    func clearConversation() {
        speechSynthesizer.stop()
        speechRecognizer.stopRecording()
        conversationTurns.removeAll()
        conversationFallbackBanner = nil
    }

    // MARK: - SwiftData Persistence & History

    private func persistRecord(
        sourceText: String,
        output: TranslationOutput,
        source: TranslationLanguage,
        target: TranslationLanguage,
        engine: TranslationEngine,
        engineDetail: String?
    ) {
        guard let context = modelContext else { return }
        let record = TranslationRecord(
            sourceText: sourceText,
            translatedText: output.translatedText,
            pronunciation: output.pronunciation,
            usageNote: output.usageNote,
            sourceLanguageCode: source.code,
            targetLanguageCode: target.code,
            engine: engine,
            engineDetail: engineDetail,
            tone: .natural,
            isFavorite: false
        )
        context.insert(record)
        try? context.save()
        activeRecordID = record.id
        isCurrentFavorite = false
        phrasebookVersion &+= 1
    }

    func saveCameraFavorite(sourceText: String, translatedText: String, source: TranslationLanguage, target: TranslationLanguage) {
        guard let context = modelContext else { return }
        let record = TranslationRecord(
            sourceText: sourceText,
            translatedText: translatedText,
            sourceLanguageCode: source.isAutoDetect ? (TranslationLanguage.detect(in: sourceText)?.code ?? "en-US") : source.code,
            targetLanguageCode: target.code,
            engine: .systemTranslation,
            engineDetail: "相机翻译",
            tone: .natural,
            isFavorite: true
        )
        context.insert(record)
        try? context.save()
        phrasebookVersion &+= 1
        showToast("已收藏")
    }

    func toggleFavoriteCurrent() {
        guard let context = modelContext else { return }
        if let activeID = activeRecordID {
            let descriptor = FetchDescriptor<TranslationRecord>(predicate: #Predicate { $0.id == activeID })
            if let existing = try? context.fetch(descriptor).first {
                existing.isFavorite.toggle()
                try? context.save()
                isCurrentFavorite = existing.isFavorite
                phrasebookVersion &+= 1
                let label = existing.isFavorite ? "已收藏" : "已取消收藏"
                showToast(label)
                AccessibilityNotification.Announcement(label).post()
                return
            }
        }
        guard !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }

        let record = TranslationRecord(
            sourceText: sourceText,
            translatedText: translatedText,
            pronunciation: pronunciation,
            usageNote: usageNote,
            sourceLanguageCode: effectiveSourceLanguage.code,
            targetLanguageCode: targetLanguage.code,
            engine: lastUsedEngine,
            engineDetail: lastUsedEngineLabel,
            tone: .natural,
            isFavorite: true
        )
        context.insert(record)
        try? context.save()
        activeRecordID = record.id
        isCurrentFavorite = true
        phrasebookVersion &+= 1
        showToast("已收藏")
        AccessibilityNotification.Announcement("已收藏").post()
    }

    func fetchAllRecords() -> [TranslationRecord] {
        guard let context = modelContext else { return [] }
        let descriptor = FetchDescriptor<TranslationRecord>(
            sortBy: [SortDescriptor(\TranslationRecord.createdAt, order: .reverse)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    func toggleFavorite(record: TranslationRecord) {
        guard let context = modelContext else { return }
        record.isFavorite.toggle()
        try? context.save()
        if activeRecordID == record.id {
            isCurrentFavorite = record.isFavorite
        }
        phrasebookVersion &+= 1
    }

    func deleteRecord(_ record: TranslationRecord) {
        guard let context = modelContext else { return }
        if activeRecordID == record.id {
            activeRecordID = nil
            isCurrentFavorite = false
        }
        context.delete(record)
        try? context.save()
        phrasebookVersion &+= 1
    }

    func loadRecordIntoCanvas(_ record: TranslationRecord) {
        cancelActiveTranslation(silent: true)
        activeInputSide = .source
        sourceLanguage = record.sourceLanguage
        targetLanguage = record.targetLanguage
        detectedSourceLanguage = nil
        sourceText = record.sourceText
        translatedText = record.translatedText
        pronunciation = record.pronunciation
        usageNote = record.usageNote
        lastUsedEngine = record.engine
        lastUsedEngineLabel = record.engineDetail ?? record.engine.displayName
        activeRecordID = record.id
        isCurrentFavorite = record.isFavorite
        currentFailure = nil
        isUsingDebugFixtureOutput = false
        selectedTab = .translate
    }

    func clearUnfavoritedHistory() {
        guard let context = modelContext else { return }
        let descriptor = FetchDescriptor<TranslationRecord>(predicate: #Predicate { !$0.isFavorite })
        if let items = try? context.fetch(descriptor) {
            for item in items {
                context.delete(item)
            }
            try? context.save()
            phrasebookVersion &+= 1
            showToast("已清空历史")
        }
    }

    // MARK: - Custom Model Profile CRUD

    func saveModelProfile(_ profile: ModelProfile, apiKey: String) throws {
        try keychain.saveKey(apiKey, for: profile.id)
        if let idx = modelProfiles.firstIndex(where: { $0.id == profile.id }) {
            modelProfiles[idx] = profile
        } else {
            modelProfiles.append(profile)
        }
        activeModelProfileID = profile.id
        AIChannelCooldownStore.shared.clear(channel: .manualProfile)
        if !chatGPTState.isConnected && !openRouterState.isConnected {
            preferredAIChannel = .manualProfile
        }
        persistProfiles()
    }

    func deleteModelProfile(_ profile: ModelProfile) {
        keychain.deleteKey(for: profile.id)
        modelProfiles.removeAll { $0.id == profile.id }
        if activeModelProfileID == profile.id {
            activeModelProfileID = modelProfiles.first?.id
        }
        AIChannelCooldownStore.shared.clear(channel: .manualProfile)
        persistProfiles()
    }

    func selectModelProfile(_ profile: ModelProfile) {
        activeModelProfileID = profile.id
        AIChannelCooldownStore.shared.clear(channel: .manualProfile)
        reconcileReasoningEffortWithActiveModel()
    }

    private func persistProfiles() {
        if let encoded = try? JSONEncoder().encode(modelProfiles) {
            defaults.set(encoded, forKey: Keys.profiles)
        }
    }

    func openModelConfigurationFromCanvas() {
        shouldOpenAddModelInSettings = true
        isSettingsPresented = true
    }

    func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
