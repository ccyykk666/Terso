import SwiftUI
import UIKit

struct TranslateHomeCanvas: View {
    @Bindable var appState: AppState
    let sourceTextView: LocalizedTextView
    let targetTextView: LocalizedTextView
    let selectSource: (TranslationLanguage) -> Void
    let selectTarget: (TranslationLanguage) -> Void
    let showLanguages: (Bool) -> Void
    let onSwap: () -> Void
    let onCommitNewTurn: () -> Void
    let onPresentFullScreen: (TranslationLanguage, TranslationLanguage, String, String?) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var swapRotation: Double = 0
    @State private var justCopied = false
    @State private var position = ScrollPosition(edge: .top)

    private var complete: Bool {
        !appState.sourceText.isEmpty && !appState.translatedText.isEmpty &&
        !appState.isTranslating && appState.currentFailure == nil
    }

    private var wide: Bool {
        (width == .regular || height == .compact) && !typeSize.isAccessibilitySize
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ForEach(appState.homeSessionCards.reversed()) { card in
                    previous(card)
                }
                workspace.id("editor")
            }
            .scrollTargetLayout()
            .frame(maxWidth: 900)
            .padding(.horizontal, 18)
            .padding(.bottom, 20)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .scrollPosition($position)
        .onChange(of: appState.homeSessionCards.first?.id) { scrollToEditor() }
        .onChange(of: appState.activeRecordID) { if !appState.isSourceFocused { scrollToEditor() } }
        .onChange(of: appState.activeOutputText) { justCopied = false }
        .onChange(of: appState.toastMessage) { if appState.toastMessage == nil { justCopied = false } }
        .overlay(alignment: .bottom) {
            if let message = appState.toastMessage {
                Text(message).font(.footnote.weight(.medium)).padding(12).glassEffect()
                    .padding(.bottom, 8).allowsHitTesting(false)
            }
        }
    }

    private func scrollToEditor() {
        withAnimation(reduceMotion ? nil : .snappy) { position.scrollTo(id: "editor", anchor: .top) }
    }

    private var workspace: some View {
        let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        return VStack(alignment: .leading, spacing: 0) {
            layout {
                editor(source: true)
                separator
                editor(source: false)
            }
            if let failure = appState.currentFailure {
                VStack(alignment: .leading, spacing: 10) {
                    Text(failure.errorDescription ?? "暂不可译").foregroundStyle(.secondary)
                    HStack {
                        Button("重试") { appState.triggerTranslation(immediate: true) }
                        Button("离线语言包") { appState.openSystemSettings() }
                    }
                }.font(.subheadline).padding(.bottom, 12)
            }
            if complete {
                actions
                if appState.includeUsageNote, appState.isUsageNoteExpanded, let note = appState.usageNote {
                    Text(note).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).padding(.vertical, 8)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, complete ? 10 : 16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24))
    }

    private var separator: some View {
        ZStack {
            Rectangle().fill(Color(uiColor: .separator))
                .frame(width: wide ? 0.5 : nil, height: wide ? nil : 0.5)
            Button {
                TersoHaptics.light()
                withAnimation(reduceMotion ? nil : .snappy) { swapRotation += 180 }
                onSwap()
            } label: {
                Image(systemName: wide ? "arrow.left.arrow.right" : "arrow.up.arrow.down")
                    .font(.subheadline.weight(.medium))
                    .rotationEffect(.degrees(swapRotation))
                    .frame(width: 32, height: 32)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground), in: Circle())
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("互换语言")
            .accessibilityIdentifier("terso.swapLanguageButton")
            .disabled(appState.speechRecognizer.isRecording)
        }
        .frame(width: wide ? 52 : nil, height: wide ? 120 : 44)
    }

    private func editor(source: Bool) -> some View {
        let isOutput = (appState.activeInputSide == .source) != source
        let value = source ? appState.sourceText : appState.translatedText
        let language = source ? appState.effectiveSourceLanguage : appState.targetLanguage
        return VStack(alignment: .leading, spacing: 0) {
            languageMenu(source: source)
            HStack(alignment: .top, spacing: 4) {
                LanguageEditor(textView: source ? sourceTextView : targetTextView,
                               state: appState, source: source, next: onCommitNewTurn)
                Group {
                    if appState.speechRecognizer.isRecording && appState.speechRecognizer.activeTag == (source ? "home.source" : "home.target") {
                        microphone(source: source, language: language, recording: true)
                    } else if appState.isTranslating && isOutput {
                        Button("停止翻译", systemImage: "stop.circle.fill") { appState.cancelActiveTranslation() }
                    } else if complete && !appState.isSourceFocused {
                        SpeechButton(state: appState, text: value, language: language, id: source ? "home.source" : "home.target")
                    } else if !value.isEmpty && !isOutput {
                        Button("清空", systemImage: "xmark.circle.fill") { appState.clearSource() }
                            .foregroundStyle(.tertiary)
                            .accessibilityIdentifier("terso.clearSourceButton")
                    } else {
                        microphone(source: source, language: language, recording: false)
                    }
                }
                .font(.title2).labelStyle(.iconOnly)
                .foregroundStyle(source ? Color.primary : TersoTheme.accent)
                .frame(width: 44, height: 44).padding(.trailing, -9)
            }
            if isOutput && appState.isTranslating {
                ProgressView().controlSize(.small).accessibilityLabel("正在翻译")
            }
            if isOutput, let note = appState.pronunciation, !note.isEmpty {
                Text(note).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, minHeight: complete || appState.isSourceFocused || wide ? 92 : 116, alignment: .topLeading)
    }

    private func microphone(source: Bool, language: TranslationLanguage, recording: Bool) -> some View {
        Button {
            if recording {
                appState.speechRecognizer.stopRecording()
            } else {
                appState.speechRecognizer.toggleRecording(locale: language.locale ?? .current,
                    tag: source ? "home.source" : "home.target") { [weak state = appState] text in
                    if source { state?.handleSourceTextChanged(text) }
                    else { state?.handleTargetTextChanged(text) }
                }
            }
        } label: {
            Image(systemName: recording ? "stop.circle.fill" : "mic")
                .symbolEffect(.pulse, isActive: recording && !reduceMotion)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .disabled(appState.speechRecognizer.isRecording && !recording)
        .accessibilityLabel(recording ? "停止语音" : "\(language.displayName)语音输入")
        .accessibilityIdentifier(source ? "terso.sourceMicButton" : "terso.targetMicButton")
    }

    private func languageMenu(source: Bool) -> some View {
        let selected = source ? appState.sourceLanguage : appState.targetLanguage
        let options = source ? TranslationLanguage.sourceLanguages : TranslationLanguage.concreteLanguages
        return Menu {
            Picker("选择语言", selection: Binding(get: { selected }, set: { choice in
                if source { selectSource(choice) } else { selectTarget(choice) }
            })) {
                ForEach(options) { Text($0.displayName).tag($0) }
            }.pickerStyle(.inline)
            Button("搜索语言", systemImage: "magnifyingglass") { showLanguages(source) }
        } label: {
            HStack(spacing: 4) {
                Text(source ? appState.sourceHeaderTitle : selected.displayName).font(.subheadline.weight(.semibold))
                Image(systemName: "chevron.up.chevron.down").font(.caption2).opacity(0.65)
            }
            .foregroundStyle(source ? Color.primary : TersoTheme.accent)
            .frame(minHeight: 32).contentShape(Rectangle())
        }
        .disabled(appState.speechRecognizer.isRecording)
        .accessibilityIdentifier(source ? "terso.sourceLanguageButton" : "terso.targetLanguageButton")
    }

    private var actions: some View {
        HStack(spacing: 4) {
            Button("全屏", systemImage: "arrow.up.left.and.arrow.down.right") {
                let input = appState.activeInputSide == .source ? appState.effectiveSourceLanguage : appState.targetLanguage
                onPresentFullScreen(input, appState.activeOutputLanguage, appState.activeOutputText, appState.pronunciation)
            }.accessibilityIdentifier("terso.fullScreenButton")
            Button(appState.isCurrentFavorite ? "取消收藏" : "收藏", systemImage: appState.isCurrentFavorite ? "star.fill" : "star") {
                appState.toggleFavoriteCurrent()
            }.accessibilityIdentifier("terso.favoriteButton")
            Button("复制", systemImage: justCopied ? "checkmark" : "doc.on.doc") {
                appState.copyTranslation()
                justCopied = true
            }.accessibilityIdentifier("terso.copyButton")
            Spacer(minLength: 0)
            Button("新翻译", systemImage: "plus", action: onCommitNewTurn)
                .accessibilityIdentifier("terso.newTranslationCardButton")
        }
        .labelStyle(.iconOnly).buttonStyle(TranslationActionStyle())
        .font(.title3).foregroundStyle(TersoTheme.accent).padding(.horizontal, -8)
    }

    private func previous(_ card: HomeSessionCard) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SavedPhrase(state: appState, language: card.sourceLanguage, text: card.sourceText,
                        id: "source.\(card.id)", translated: false)
            Divider()
            SavedPhrase(state: appState, language: card.targetLanguage, text: card.translatedText,
                        id: "target.\(card.id)", translated: true)
            HStack(spacing: 4) {
                Button("全屏", systemImage: "arrow.up.left.and.arrow.down.right") {
                    onPresentFullScreen(card.sourceLanguage, card.targetLanguage, card.translatedText, card.pronunciation)
                }
                Button("收藏", systemImage: card.isFavorite ? "star.fill" : "star") { appState.toggleFavoriteSessionCard(card) }
                Button("复制", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = card.translatedText
                    appState.showToast("已复制")
                }
                Spacer()
                Menu("更多", systemImage: "ellipsis") {
                    Button("重新打开", systemImage: "pencil") {
                        appState.loadSessionCardIntoActive(card)
                        appState.removeSessionCard(card)
                        scrollToEditor()
                    }
                    Button("移除", systemImage: "trash", role: .destructive) { appState.removeSessionCard(card) }
                }
            }
            .labelStyle(.iconOnly).buttonStyle(TranslationActionStyle())
            .font(.title3).foregroundStyle(TersoTheme.accent).padding(.horizontal, -8)
        }
        .padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 8)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24))
    }
}

struct TranslationActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.4 : 1)
    }
}

struct SpeechButton: View {
    let state: AppState
    let text: String
    let language: TranslationLanguage
    let id: String
    var body: some View {
        let playing = state.speechSynthesizer.speakingIdentifier == id
        Button(playing ? "停止" : "朗读", systemImage: playing ? "stop.circle.fill" : "play.circle.fill") {
            state.speechSynthesizer.toggleSpeak(text, language: language, identifier: id)
        }
        .font(.title2).labelStyle(.iconOnly).buttonStyle(TranslationActionStyle())
    }
}

struct SavedPhrase: View {
    let state: AppState
    let language: TranslationLanguage
    let text: String
    let id: String
    let translated: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(language.displayName).font(.subheadline.weight(.semibold))
            HStack {
                Text(text).font(.title2.weight(.semibold)).textSelection(.enabled)
                Spacer(minLength: 4)
                SpeechButton(state: state, text: text, language: language, id: id)
            }
        }
        .foregroundStyle(translated ? TersoTheme.accent : Color.primary)
    }
}
