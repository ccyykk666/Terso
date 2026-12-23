import Foundation
import SwiftData
import SwiftUI
import Translation
import UIKit

@Observable
@MainActor
final class AppState {
    // MARK: - Navigation & Sheets
    var selectedTab: TersoTab = .translate
    var isSettingsPresented = false
    var shouldOpenAddModelInSettings = false
    var isFullScreenPresented = false

    // MARK: - Preferences (UserDefaults, non-secret)
    var defaultEngine: TranslationEngine {
        didSet { defaults.set(defaultEngine.rawValue, forKey: Keys.defaultEngine) }
    }
    var selectedEngine: TranslationEngine
    var selectedTone: TranslationTone {
        didSet { defaults.set(selectedTone.rawValue, forKey: Keys.defaultTone) }
    }
    var includeUsageNote: Bool {
        didSet { defaults.set(includeUsageNote, forKey: Keys.includeUsageNote) }
    }
    var autoSwitchKeyboard: Bool {
        didSet { defaults.set(autoSwitchKeyboard, forKey: Keys.autoSwitchKeyboard) }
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

    // MARK: - Language State (Tab 1)
    var sourceLanguage: TranslationLanguage = .chineseSimplified
    var targetLanguage: TranslationLanguage = .japanese
    var detectedSourceLanguage: TranslationLanguage?
    var activeKeyboardPrimaryLanguage: String?

    // MARK: - Translation Canvas State (Tab 1)
    var sourceText: String = ""
    var isSourceFocused: Bool = false
    var translatedText: String = ""
    var pronunciation: String?
    var usageNote: String?
    var isUsageNoteExpanded: Bool = false
    var isTranslating: Bool = false
    var isUsingDebugFixtureOutput: Bool = false
    var currentFailure: TranslationFailure?
    var activeRecordID: UUID?
    var isCurrentFavorite: Bool = false
    var toastMessage: String?
    var isOCRRecognizing: Bool = false
    var phrasebookVersion: Int = 0
    var keyboardToastText: String?
    private var keyboardToastTask: Task<Void, Never>?

    // System Translation bridge configuration (Apple Translation framework)
    var systemTranslationConfiguration: TranslationSession.Configuration?
    private var pendingSystemRequestID: UUID?
    private var pendingSystemText: String?
    private var pendingSystemConversationTurnID: UUID?

    // MARK: - Conversation State (Tab 2)
    var topLanguage: TranslationLanguage = .japanese
    var bottomLanguage: TranslationLanguage = .chineseSimplified
    var isTopFlipped: Bool = true
    var autoSpeakConversation: Bool = true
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
    let customModelService: CustomModelService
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
        static let defaultEngine = "terso.defaultEngine"
        static let defaultTone = "terso.defaultTone"
        static let includeUsageNote = "terso.includeUsageNote"
        static let autoSwitchKeyboard = "terso.autoSwitchKeyboard"
        static let profiles = "terso.modelProfiles"
        static let activeProfileID = "terso.activeProfileID"
        static let debugFixtureEnabled = "terso.debugFixtureEnabled"
    }

    init(
        defaults: UserDefaults = .standard,
        keychain: KeychainStore = KeychainStore(),
        customModelService: CustomModelService = CustomModelService()
    ) {
        self.defaults = defaults
        self.keychain = keychain
        self.customModelService = customModelService

        let savedEngine = defaults.string(forKey: Keys.defaultEngine)
            .flatMap(TranslationEngine.init(rawValue:)) ?? .customModel
        self.defaultEngine = savedEngine
        self.selectedEngine = savedEngine

        self.selectedTone = defaults.string(forKey: Keys.defaultTone)
            .flatMap(TranslationTone.init(rawValue:)) ?? .natural
        self.includeUsageNote = defaults.object(forKey: Keys.includeUsageNote) as? Bool ?? true
        self.autoSwitchKeyboard = defaults.object(forKey: Keys.autoSwitchKeyboard) as? Bool ?? true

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

        refreshAppleIntelligenceAvailability()
    }

    // MARK: - Computed Properties

    var activeModelProfile: ModelProfile? {
        if let id = activeModelProfileID, let match = modelProfiles.first(where: { $0.id == id }) {
            return match
        }
        return modelProfiles.first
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
        if sourceLanguage.isAutoDetect {
            return detectedSourceLanguage?.keyboardBadgeText
        }
        return sourceLanguage.keyboardBadgeText
    }

    var engineStatusBadgeText: String? {
        switch selectedEngine {
        case .appleIntelligence:
            #if DEBUG
            if debugFixtureEnabled { return "端侧" }
            #endif
            return appleIntelligenceAvailability.canvasBadgeText
        case .systemTranslation:
            return nil
        case .customModel:
            if let profile = activeModelProfile {
                return profile.badgeText
            }
            return "未配置"
        }
    }

    func engineUIDotColor(for engine: TranslationEngine) -> UIColor {
        switch engine {
        case .appleIntelligence:
            #if DEBUG
            if debugFixtureEnabled { return TersoTheme.uiEngineAppleAI }
            #endif
            return appleIntelligenceAvailability.isAvailable ? TersoTheme.uiEngineAppleAI : .tertiaryLabel
        case .systemTranslation:
            return TersoTheme.uiEngineSystem
        case .customModel:
            if currentFailure != nil && selectedEngine == .customModel && activeModelProfile != nil {
                return TersoTheme.uiDanger
            }
            return activeModelProfile != nil ? TersoTheme.uiEngineCustom : TersoTheme.uiWarning
        }
    }

    func engineDotColor(for engine: TranslationEngine) -> Color {
        switch engine {
        case .appleIntelligence:
            #if DEBUG
            if debugFixtureEnabled { return TersoTheme.engineAppleAI }
            #endif
            return appleIntelligenceAvailability.isAvailable ? TersoTheme.engineAppleAI : Color(.tertiaryLabel)
        case .systemTranslation:
            return TersoTheme.engineSystem
        case .customModel:
            if currentFailure != nil && selectedEngine == .customModel && activeModelProfile != nil {
                return TersoTheme.danger
            }
            return activeModelProfile != nil ? TersoTheme.engineCustom : TersoTheme.warning
        }
    }

    // MARK: - Availability

    func refreshAppleIntelligenceAvailability() {
        appleIntelligenceAvailability = appleIntelligenceService.currentAvailability()
    }

    // MARK: - Language Actions

    func selectSourceLanguage(_ language: TranslationLanguage) {
        if !language.isAutoDetect && language == targetLanguage {
            targetLanguage = sourceLanguage.isAutoDetect ? .english : sourceLanguage
        }
        sourceLanguage = language
        if !language.isAutoDetect {
            detectedSourceLanguage = nil
        }
        flashKeyboardBadgeIfNeeded()
        if !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            triggerTranslation(immediate: true)
        }
    }

    func selectTargetLanguage(_ language: TranslationLanguage) {
        if !sourceLanguage.isAutoDetect && language == sourceLanguage {
            sourceLanguage = targetLanguage
            flashKeyboardBadgeIfNeeded()
        }
        targetLanguage = language
        if !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            triggerTranslation(immediate: true)
        }
    }

    func swapLanguages() {
        let currentSource = sourceLanguage.isAutoDetect ? (detectedSourceLanguage ?? .chineseSimplified) : sourceLanguage
        let currentTarget = targetLanguage
        sourceLanguage = currentTarget
        targetLanguage = currentSource
        detectedSourceLanguage = nil
        flashKeyboardBadgeIfNeeded()

        if !translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sourceText = translatedText
            translatedText = ""
            pronunciation = nil
            usageNote = nil
            triggerTranslation(immediate: true)
        }
    }

    func flashKeyboardBadgeIfNeeded() {
        keyboardToastTask?.cancel()
        guard let badge = keyboardBadgeText else {
            keyboardToastText = nil
            return
        }
        keyboardToastText = badge
        keyboardToastTask = Task {
            try? await Task.sleep(for: .seconds(2.2))
            if !Task.isCancelled {
                keyboardToastText = nil
            }
        }
    }

    // MARK: - Engine & Tone Switching

    func selectEngine(_ engine: TranslationEngine) {
        guard selectedEngine != engine else { return }
        cancelActiveTranslation(silent: true)
        selectedEngine = engine
        currentFailure = nil
        if !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            triggerTranslation(immediate: true)
        }
    }

    func selectTone(_ tone: TranslationTone) {
        guard selectedTone != tone else { return }
        selectedTone = tone
        if selectedEngine == .customModel, !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            triggerTranslation(immediate: true)
        }
    }

    func handleSourceTextChanged(_ newText: String) {
        sourceText = newText
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            cancelActiveTranslation(silent: true)
            translatedText = ""
            pronunciation = nil
            usageNote = nil
            currentFailure = nil
            detectedSourceLanguage = nil
            activeRecordID = nil
            isCurrentFavorite = false
            isUsingDebugFixtureOutput = false
            return
        }

        if sourceLanguage.isAutoDetect {
            detectedSourceLanguage = TranslationLanguage.detect(in: trimmed)
        }
        triggerTranslation(immediate: false)
    }

    func clearSource() {
        handleSourceTextChanged("")
    }

    func pasteFromClipboard() {
        guard let pasted = UIPasteboard.general.string,
              !pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            showToast("剪贴板为空")
            return
        }
        handleSourceTextChanged(pasted)
        triggerTranslation(immediate: true)
    }

    func copyTranslation() {
        let text = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        UIPasteboard.general.string = text
        showToast("已复制")
        AccessibilityNotification.Announcement("已复制").post()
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

    // MARK: - Translation Execution & Cancellation

    func cancelActiveTranslation(silent: Bool = true) {
        debounceTask?.cancel()
        debounceTask = nil
        activeTranslationTask?.cancel()
        activeTranslationTask = nil
        pendingSystemRequestID = nil
        pendingSystemText = nil
        activeRequestID = UUID()
        isTranslating = false
        if silent {
            // Never show an error alert on user cancellation or superseding input.
        }
    }

    func triggerTranslation(immediate: Bool) {
        let text = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        debounceTask?.cancel()
        activeTranslationTask?.cancel()

        let requestID = UUID()
        activeRequestID = requestID

        if immediate {
            startTranslation(text: text, requestID: requestID)
        } else {
            debounceTask = Task {
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled, self.activeRequestID == requestID else { return }
                self.startTranslation(text: text, requestID: requestID)
            }
        }
    }

    private func startTranslation(text: String, requestID: UUID) {
        currentFailure = nil
        isTranslating = true
        isUsingDebugFixtureOutput = false

        switch selectedEngine {
        case .customModel:
            guard let profile = activeModelProfile else {
                isTranslating = false
                translatedText = ""
                pronunciation = nil
                usageNote = nil
                currentFailure = .unconfiguredCustomModel
                return
            }
            let apiKey = keychain.loadKey(for: profile.id) ?? ""
            guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                isTranslating = false
                currentFailure = .unauthorized
                return
            }

            translatedText = ""
            pronunciation = nil
            usageNote = nil

            let src = sourceLanguage
            let dst = targetLanguage
            let tone = selectedTone
            let includeNote = includeUsageNote

            activeTranslationTask = Task {
                do {
                    let stream = customModelService.streamTranslate(
                        text: text,
                        source: src,
                        target: dst,
                        tone: tone,
                        includeUsageNote: includeNote,
                        profile: profile,
                        apiKey: apiKey
                    )
                    var latest: TranslationOutput?
                    for try await partial in stream {
                        guard self.activeRequestID == requestID, !Task.isCancelled else { return }
                        latest = partial
                        self.translatedText = partial.translatedText
                        self.pronunciation = partial.pronunciation
                        self.usageNote = partial.usageNote
                    }
                    guard self.activeRequestID == requestID, !Task.isCancelled else { return }
                    self.isTranslating = false
                    if let latest, !latest.translatedText.isEmpty {
                        self.persistRecord(
                            sourceText: text,
                            output: latest,
                            source: self.effectiveSourceLanguage,
                            target: dst,
                            engine: .customModel,
                            engineDetail: profile.badgeText,
                            tone: tone
                        )
                    }
                } catch let failure as TranslationFailure {
                    guard self.activeRequestID == requestID, !Task.isCancelled else { return }
                    self.isTranslating = false
                    self.currentFailure = failure
                } catch {
                    guard self.activeRequestID == requestID, !Task.isCancelled else { return }
                    self.isTranslating = false
                    self.currentFailure = .incompatibleResponse
                }
            }

        case .appleIntelligence:
            refreshAppleIntelligenceAvailability()
            #if DEBUG
            let fixtureOn = debugFixtureEnabled
            #else
            let fixtureOn = false
            #endif

            if !fixtureOn && !appleIntelligenceAvailability.isAvailable {
                isTranslating = false
                translatedText = ""
                pronunciation = nil
                usageNote = nil
                currentFailure = .appleIntelligenceUnavailable(appleIntelligenceAvailability)
                return
            }

            translatedText = ""
            pronunciation = nil
            usageNote = nil

            let src = sourceLanguage
            let dst = targetLanguage

            activeTranslationTask = Task {
                do {
                    let stream = appleIntelligenceService.streamTranslate(
                        text: text,
                        source: src,
                        target: dst,
                        debugFixtureEnabled: fixtureOn
                    )
                    var latest: TranslationOutput?
                    for try await partial in stream {
                        guard self.activeRequestID == requestID, !Task.isCancelled else { return }
                        latest = partial
                        self.translatedText = partial.translatedText
                        self.pronunciation = partial.pronunciation
                        self.usageNote = partial.usageNote
                        self.isUsingDebugFixtureOutput = partial.isDebugFixture
                    }
                    guard self.activeRequestID == requestID, !Task.isCancelled else { return }
                    self.isTranslating = false
                    if let latest, !latest.translatedText.isEmpty {
                        self.persistRecord(
                            sourceText: text,
                            output: latest,
                            source: self.effectiveSourceLanguage,
                            target: dst,
                            engine: .appleIntelligence,
                            engineDetail: self.engineStatusBadgeText,
                            tone: .natural
                        )
                    }
                } catch let failure as TranslationFailure {
                    guard self.activeRequestID == requestID, !Task.isCancelled else { return }
                    self.isTranslating = false
                    self.currentFailure = failure
                } catch {
                    guard self.activeRequestID == requestID, !Task.isCancelled else { return }
                    self.isTranslating = false
                    self.currentFailure = .customMessage("Apple 智能暂不可用")
                }
            }

        case .systemTranslation:
            #if DEBUG
            if debugFixtureEnabled {
                translatedText = ""
                pronunciation = nil
                usageNote = nil
                let dst = targetLanguage
                let src = sourceLanguage
                activeTranslationTask = Task {
                    do {
                        let stream = appleIntelligenceService.streamTranslate(
                            text: text,
                            source: src,
                            target: dst,
                            debugFixtureEnabled: true
                        )
                        var latest: TranslationOutput?
                        for try await partial in stream {
                            guard self.activeRequestID == requestID, !Task.isCancelled else { return }
                            latest = partial
                            self.translatedText = partial.translatedText
                            self.pronunciation = partial.pronunciation
                            self.usageNote = nil
                            self.isUsingDebugFixtureOutput = true
                        }
                        guard self.activeRequestID == requestID, !Task.isCancelled else { return }
                        self.isTranslating = false
                        if let latest, !latest.translatedText.isEmpty {
                            self.persistRecord(
                                sourceText: text,
                                output: latest,
                                source: self.effectiveSourceLanguage,
                                target: dst,
                                engine: .systemTranslation,
                                engineDetail: "离线",
                                tone: .natural
                            )
                        }
                    } catch {
                        guard self.activeRequestID == requestID, !Task.isCancelled else { return }
                        self.isTranslating = false
                    }
                }
                return
            }
            #endif

            translatedText = ""
            pronunciation = nil
            usageNote = nil
            pendingSystemRequestID = requestID
            pendingSystemText = text
            pendingSystemConversationTurnID = nil

            let srcLang = sourceLanguage.isAutoDetect ? nil : sourceLanguage.localeLanguage
            let dstLang = targetLanguage.localeLanguage
            if systemTranslationConfiguration == nil {
                systemTranslationConfiguration = TranslationSession.Configuration(source: srcLang, target: dstLang)
            } else {
                systemTranslationConfiguration?.source = srcLang
                systemTranslationConfiguration?.target = dstLang
                systemTranslationConfiguration?.invalidate()
            }
        }
    }

    struct SystemTranslationJob: Sendable {
        let requestID: UUID
        let text: String
        let conversationTurnID: UUID?
    }

    func takePendingSystemTranslationJob() -> SystemTranslationJob? {
        guard let requestID = pendingSystemRequestID,
              let text = pendingSystemText
        else { return nil }
        return SystemTranslationJob(
            requestID: requestID,
            text: text,
            conversationTurnID: pendingSystemConversationTurnID
        )
    }

    func completeSystemTranslation(job: SystemTranslationJob, targetText: String) {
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
        translatedText = targetText
        pronunciation = nil
        usageNote = nil
        isTranslating = false
        currentFailure = nil

        persistRecord(
            sourceText: job.text,
            output: TranslationOutput(translatedText: targetText),
            source: effectiveSourceLanguage,
            target: targetLanguage,
            engine: .systemTranslation,
            engineDetail: "离线",
            tone: .natural
        )
    }

    func failSystemTranslation(job: SystemTranslationJob) {
        if let turnID = job.conversationTurnID {
            if let index = conversationTurns.firstIndex(where: { $0.id == turnID }) {
                conversationTurns[index].translatedText = "系统翻译不可用"
                conversationTurns[index].isStreaming = false
            }
            return
        }
        guard activeRequestID == job.requestID else { return }
        isTranslating = false
        currentFailure = .systemTranslationUnavailable("系统翻译不可用")
    }

    // MARK: - Conversation Actions (Tab 2)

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

        // Pick an available engine; fall back gracefully with a subtle banner when needed.
        var engineToUse = selectedEngine
        conversationFallbackBanner = nil

        if engineToUse == .customModel && activeModelProfile == nil {
            engineToUse = .systemTranslation
            conversationFallbackBanner = "已切至系统翻译"
        } else if engineToUse == .appleIntelligence {
            refreshAppleIntelligenceAvailability()
            #if DEBUG
            let available = appleIntelligenceAvailability.isAvailable || debugFixtureEnabled
            #else
            let available = appleIntelligenceAvailability.isAvailable
            #endif
            if !available {
                if activeModelProfile != nil {
                    engineToUse = .customModel
                    conversationFallbackBanner = "已切至自定义模型"
                } else {
                    engineToUse = .systemTranslation
                    conversationFallbackBanner = "已切至系统翻译"
                }
            }
        }

        switch engineToUse {
        case .customModel:
            guard let profile = activeModelProfile else { return }
            let apiKey = keychain.loadKey(for: profile.id) ?? ""
            Task {
                do {
                    let stream = customModelService.streamTranslate(
                        text: text,
                        source: src,
                        target: dst,
                        tone: selectedTone,
                        includeUsageNote: false,
                        profile: profile,
                        apiKey: apiKey
                    )
                    var finalResult = ""
                    for try await partial in stream {
                        finalResult = partial.translatedText
                        if let idx = self.conversationTurns.firstIndex(where: { $0.id == turnID }) {
                            self.conversationTurns[idx].translatedText = partial.translatedText
                        }
                    }
                    if let idx = self.conversationTurns.firstIndex(where: { $0.id == turnID }) {
                        self.conversationTurns[idx].isStreaming = false
                    }
                    if !finalResult.isEmpty {
                        self.persistRecord(
                            sourceText: text,
                            output: TranslationOutput(translatedText: finalResult),
                            source: src,
                            target: dst,
                            engine: .customModel,
                            engineDetail: profile.badgeText,
                            tone: self.selectedTone
                        )
                        if self.autoSpeakConversation {
                            self.speechSynthesizer.speak(finalResult, language: dst, identifier: turnID.uuidString)
                        }
                    }
                } catch {
                    if let idx = self.conversationTurns.firstIndex(where: { $0.id == turnID }) {
                        self.conversationTurns[idx].translatedText = (error as? LocalizedError)?.errorDescription ?? "翻译失败，请稍后重试。"
                        self.conversationTurns[idx].isStreaming = false
                    }
                }
            }

        case .appleIntelligence:
            #if DEBUG
            let fixtureOn = debugFixtureEnabled
            #else
            let fixtureOn = false
            #endif
            Task {
                do {
                    let stream = appleIntelligenceService.streamTranslate(
                        text: text,
                        source: src,
                        target: dst,
                        debugFixtureEnabled: fixtureOn
                    )
                    var finalResult = ""
                    for try await partial in stream {
                        finalResult = partial.translatedText
                        if let idx = self.conversationTurns.firstIndex(where: { $0.id == turnID }) {
                            self.conversationTurns[idx].translatedText = partial.translatedText
                        }
                    }
                    if let idx = self.conversationTurns.firstIndex(where: { $0.id == turnID }) {
                        self.conversationTurns[idx].isStreaming = false
                    }
                    if !finalResult.isEmpty {
                        self.persistRecord(
                            sourceText: text,
                            output: TranslationOutput(translatedText: finalResult, isDebugFixture: fixtureOn),
                            source: src,
                            target: dst,
                            engine: .appleIntelligence,
                            engineDetail: self.appleIntelligenceAvailability.canvasBadgeText,
                            tone: .natural
                        )
                        if self.autoSpeakConversation {
                            self.speechSynthesizer.speak(finalResult, language: dst, identifier: turnID.uuidString)
                        }
                    }
                } catch {
                    if let idx = self.conversationTurns.firstIndex(where: { $0.id == turnID }) {
                        self.conversationTurns[idx].translatedText = (error as? LocalizedError)?.errorDescription ?? "Apple 智能暂不可用。"
                        self.conversationTurns[idx].isStreaming = false
                    }
                }
            }

        case .systemTranslation:
            #if DEBUG
            if debugFixtureEnabled {
                Task {
                    let stream = appleIntelligenceService.streamTranslate(
                        text: text,
                        source: src,
                        target: dst,
                        debugFixtureEnabled: true
                    )
                    var finalResult = ""
                    do {
                        for try await partial in stream {
                            finalResult = partial.translatedText
                            if let idx = self.conversationTurns.firstIndex(where: { $0.id == turnID }) {
                                self.conversationTurns[idx].translatedText = partial.translatedText
                            }
                        }
                    } catch {
                        // Fixture cancelled
                    }
                    if let idx = self.conversationTurns.firstIndex(where: { $0.id == turnID }) {
                        self.conversationTurns[idx].translatedText = finalResult
                        self.conversationTurns[idx].isStreaming = false
                    }
                    if !finalResult.isEmpty, self.autoSpeakConversation {
                        self.speechSynthesizer.speak(finalResult, language: dst, identifier: turnID.uuidString)
                    }
                }
                return
            }
            #endif

            pendingSystemRequestID = UUID()
            pendingSystemText = text
            pendingSystemConversationTurnID = turnID
            if systemTranslationConfiguration == nil {
                systemTranslationConfiguration = TranslationSession.Configuration(
                    source: src.localeLanguage,
                    target: dst.localeLanguage
                )
            } else {
                systemTranslationConfiguration?.source = src.localeLanguage
                systemTranslationConfiguration?.target = dst.localeLanguage
                systemTranslationConfiguration?.invalidate()
            }
        }
    }

    private static func collectStream(_ stream: AsyncThrowingStream<TranslationOutput, Error>) async throws -> [TranslationOutput] {
        var items: [TranslationOutput] = []
        for try await item in stream {
            items.append(item)
        }
        return items
    }

    func clearConversation() {
        speechSynthesizer.stop()
        speechRecognizer.stopRecording()
        conversationTurns.removeAll()
        conversationFallbackBanner = nil
    }

    // MARK: - SwiftData Persistence & Phrasebook

    private func persistRecord(
        sourceText: String,
        output: TranslationOutput,
        source: TranslationLanguage,
        target: TranslationLanguage,
        engine: TranslationEngine,
        engineDetail: String?,
        tone: TranslationTone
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
            tone: tone,
            isFavorite: false
        )
        context.insert(record)
        try? context.save()
        activeRecordID = record.id
        isCurrentFavorite = false
        phrasebookVersion &+= 1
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
            engine: selectedEngine,
            engineDetail: engineStatusBadgeText,
            tone: selectedTone,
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
        sourceLanguage = record.sourceLanguage
        targetLanguage = record.targetLanguage
        detectedSourceLanguage = nil
        sourceText = record.sourceText
        translatedText = record.translatedText
        pronunciation = record.pronunciation
        usageNote = record.usageNote
        selectedEngine = record.engine
        selectedTone = record.tone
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
        persistProfiles()

        if selectedEngine == .customModel, currentFailure == .unconfiguredCustomModel {
            currentFailure = nil
            if !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                triggerTranslation(immediate: true)
            }
        }
    }

    func deleteModelProfile(_ profile: ModelProfile) {
        keychain.deleteKey(for: profile.id)
        modelProfiles.removeAll { $0.id == profile.id }
        if activeModelProfileID == profile.id {
            activeModelProfileID = modelProfiles.first?.id
        }
        persistProfiles()
    }

    func selectModelProfile(_ profile: ModelProfile) {
        activeModelProfileID = profile.id
        if selectedEngine == .customModel, !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            triggerTranslation(immediate: true)
        }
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
