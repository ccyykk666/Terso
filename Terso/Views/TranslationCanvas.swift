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

    private var springMotion: Animation {
        reduceMotion ? .easeInOut(duration: 0.20) : .spring(duration: 0.40, bounce: 0.14)
    }

    private var cardTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .move(edge: .top).combined(with: .opacity),
                removal: .opacity
            )
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                bilingualCard

                if let message = appState.toastMessage ?? appState.keyboardToastText {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .transition(.opacity)
                }

                if !appState.homeSessionCards.isEmpty {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        Text("本次翻译")
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                            .padding(.top, 8)
                        ForEach(appState.homeSessionCards) { card in
                            HomeSessionCardView(
                                card: card,
                                appState: appState,
                                onReopen: {
                                    withAnimation(springMotion) {
                                        appState.loadSessionCardIntoActive(card)
                                        position.scrollTo(edge: .top)
                                    }
                                },
                                onFullScreen: {
                                    onPresentFullScreen(
                                        card.sourceLanguage,
                                        card.targetLanguage,
                                        card.translatedText,
                                        card.pronunciation
                                    )
                                }
                            )
                            .transition(cardTransition)
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: 1000)
            .padding(.horizontal, TersoTheme.horizontalPadding)
            .padding(.top, 4)
            .padding(.bottom, 20)
            .animation(springMotion, value: appState.homeSessionCards.map(\.id))
            .animation(springMotion, value: appState.translatedText.isEmpty)
            .animation(.easeInOut(duration: 0.2), value: appState.toastMessage)
            .animation(.easeInOut(duration: 0.2), value: appState.keyboardToastText)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .scrollPosition($position)
        .onChange(of: appState.activeOutputText) { justCopied = false }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .scrollDismissesKeyboard(.interactively)
    }

    private var wide: Bool {
        (width == .regular || height == .compact) && !typeSize.isAccessibilitySize
    }

    private var bilingualCard: some View {
        let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        return VStack(alignment: .leading, spacing: 0) {
            layout {
                sourceSection.frame(maxWidth: .infinity)
                dividerWithSwapButton
                targetSection.frame(maxWidth: .infinity)
            }
            resultActions
                .padding(.horizontal, 16)
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: TersoTheme.mainCardRadius, style: .continuous))
    }

    @ViewBuilder private var resultActions: some View {
        let hasOutput = !appState.activeOutputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasOutput && !appState.isTranslating && appState.currentFailure == nil {
            VStack(alignment: .leading, spacing: 8) {
                Divider()
                translationToolbar
                if appState.includeUsageNote,
                   appState.isUsageNoteExpanded,
                   let note = appState.usageNote, !note.isEmpty {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(.top, 2)
                        .transition(.opacity)
                }
            }
            .padding(.bottom, 12)
            .transition(.opacity)
        }
    }

    private var sourceSection: some View {
        let recording = appState.speechRecognizer.isRecording && appState.speechRecognizer.activeTag == "home.source"
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                languageMenu(isSource: true)
                Spacer()
                if !appState.sourceText.isEmpty || !appState.translatedText.isEmpty {
                    Button {
                        if appState.speechRecognizer.isRecording {
                            appState.speechRecognizer.stopRecording()
                        }
                        withAnimation(springMotion) {
                            appState.clearSource()
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("清空")
                    .accessibilityIdentifier("terso.clearSourceButton")
                } else if !appState.speechRecognizer.isRecording {
                    PasteButton(payloadType: String.self) { items in
                        guard appState.sourceText.isEmpty, appState.translatedText.isEmpty,
                              !appState.speechRecognizer.isRecording, let text = items.first else { return }
                        targetTextView.resignFirstResponder()
                        appState.pasteSource(text)
                    }
                    .controlSize(.small)
                    .tint(TersoTheme.accent)
                    .accessibilityIdentifier("terso.pasteButton")
                }
            }

            HStack(alignment: .top, spacing: 8) {
                LanguageEditor(textView: sourceTextView, state: appState, source: true, next: onCommitNewTurn)

                Button {
                    if recording {
                        appState.speechRecognizer.stopRecording()
                    } else {
                        let locale = appState.effectiveSourceLanguage.locale ?? Locale(identifier: "zh-Hans")
                        appState.speechRecognizer.toggleRecording(locale: locale, tag: "home.source") { [weak state = appState] text in
                            state?.handleSourceTextChanged(text)
                        }
                    }
                } label: {
                    Image(systemName: recording ? "stop.fill" : "mic")
                        .font(.system(size: 20, weight: .regular))
                        .foregroundStyle(recording ? Color.red : Color.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(recording ? "停止语音" : "源语言语音输入")
                .disabled(appState.speechRecognizer.isRecording && !recording)
                .accessibilityIdentifier("terso.sourceMicButton")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
        .frame(minHeight: 102, alignment: .topLeading)
    }

    // MARK: - Center Divider + Swap Button

    private var dividerWithSwapButton: some View {
        ZStack {
            Rectangle()
                .fill(Color(uiColor: .separator))
                .frame(width: wide ? 0.5 : nil, height: wide ? nil : 0.5)
                .padding(wide ? .vertical : .horizontal, 16)

            Button {
                TersoHaptics.light()
                withAnimation(reduceMotion ? .easeInOut(duration: 0.18) : .spring(duration: 0.36, bounce: 0.22)) {
                    swapRotation += 180
                }
                onSwap()
            } label: {
                Image(systemName: wide ? "arrow.left.arrow.right" : "arrow.up.arrow.down")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(TersoTheme.accent)
                    .rotationEffect(.degrees(swapRotation))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel("互换源语言与目标语言")
            .accessibilityIdentifier("terso.swapLanguageButton")
        }
        .frame(width: wide ? 44 : nil, height: wide ? 120 : 44)
    }

    // MARK: - Bottom Half (Target)

    private var targetSection: some View {
        let recording = appState.speechRecognizer.isRecording && appState.speechRecognizer.activeTag == "home.target"

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                languageMenu(isSource: false)
                Spacer()
                if appState.isTranslating {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Button("停止") {
                            appState.cancelActiveTranslation(silent: true)
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                    .transition(.opacity)
                }
            }

            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    LanguageEditor(textView: targetTextView, state: appState, source: false, next: onCommitNewTurn)

                    if let pron = appState.pronunciation, !pron.isEmpty {
                        Text(pron)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .transition(.opacity)
                    }

                    if let failure = appState.currentFailure {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(failure.errorDescription ?? "暂不可译")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 16) {
                                Button("重试") {
                                    appState.triggerTranslation(immediate: true)
                                }
                                .font(.subheadline.weight(.medium))
                                Button("离线语言包") {
                                    appState.openSystemSettings()
                                }
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(.top, 2)
                        .transition(.opacity)
                    }
                }

                Button {
                    if recording {
                        appState.speechRecognizer.stopRecording()
                    } else {
                        let locale = appState.targetLanguage.locale ?? Locale(identifier: "zh-Hans")
                        appState.speechRecognizer.toggleRecording(locale: locale, tag: "home.target") { [weak state = appState] text in
                            state?.handleTargetTextChanged(text)
                        }
                    }
                } label: {
                    Image(systemName: recording ? "stop.fill" : "mic")
                        .font(.system(size: 20, weight: .regular))
                        .foregroundStyle(recording ? Color.red : TersoTheme.accent)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(recording ? "停止语音" : "目标语言语音输入")
                .disabled(appState.speechRecognizer.isRecording && !recording)
                .accessibilityIdentifier("terso.targetMicButton")
            }

        }
        .padding(.horizontal, 16)
        .padding(.top, wide ? 14 : 10)
        .padding(.bottom, 12)
        .frame(minHeight: 102, alignment: .topLeading)
    }

    private var translationToolbar: some View {
        let speaking = appState.speechSynthesizer.speakingIdentifier == "home.output"
        let hasNote = appState.includeUsageNote && !(appState.usageNote?.isEmpty ?? true)

        return VStack(spacing: 4) {
            HStack(spacing: 0) {
                Button {
                    appState.speechSynthesizer.toggleSpeak(
                        appState.activeOutputText,
                        language: appState.activeOutputLanguage,
                        identifier: "home.output"
                    )
                } label: {
                    Image(systemName: speaking ? "stop.fill" : "speaker.wave.2")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(speaking ? "停止" : "朗读")

                Spacer(minLength: 0)
                Button {
                    TersoHaptics.light()
                    appState.copyTranslation()
                    withAnimation(springMotion) {
                        justCopied = true
                    }
                    Task {
                        try? await Task.sleep(for: .seconds(1.4))
                        withAnimation(springMotion) {
                            justCopied = false
                        }
                    }
                } label: {
                    Image(systemName: justCopied ? "checkmark" : "doc.on.doc")
                        .font(.body)
                        .foregroundStyle(TersoTheme.accent)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(justCopied ? "已复制" : "复制")
                .accessibilityIdentifier("terso.copyButton")

                Spacer(minLength: 0)
                Button {
                    withAnimation(springMotion) {
                        appState.toggleFavoriteCurrent()
                    }
                } label: {
                    Image(systemName: appState.isCurrentFavorite ? "star.fill" : "star")
                        .font(.body)
                        .foregroundStyle(appState.isCurrentFavorite ? TersoTheme.favoriteGold : .secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(appState.isCurrentFavorite ? "已收藏" : "收藏")
                .accessibilityIdentifier("terso.favoriteButton")

                Spacer(minLength: 0)
                Button {
                    let input = appState.activeInputSide == .source ? appState.effectiveSourceLanguage : appState.targetLanguage
                    onPresentFullScreen(input, appState.activeOutputLanguage, appState.activeOutputText, appState.pronunciation)
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("全屏")
                .accessibilityIdentifier("terso.fullScreenButton")

                if hasNote {
                    Spacer(minLength: 0)
                    Button {
                        withAnimation(springMotion) {
                            appState.isUsageNoteExpanded.toggle()
                        }
                    } label: {
                        Image(systemName: "sparkles")
                            .font(.body)
                            .foregroundStyle(appState.isUsageNoteExpanded ? TersoTheme.accent : .secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("表达说明")
                }
            }

            HStack {
                if let label = appState.lastUsedEngineLabel, !label.isEmpty {
                    Text(label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .accessibilityIdentifier("terso.engineSourceTag")
                }
                Spacer(minLength: 4)
                Button("新翻译", systemImage: "plus.bubble") {
                    withAnimation(springMotion) {
                        onCommitNewTurn()
                        position.scrollTo(edge: .top)
                    }
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.bordered)
                .tint(TersoTheme.accent)
                .layoutPriority(1)
                .accessibilityIdentifier("terso.newTranslationCardButton")
            }
        }
    }

    private func languageMenu(isSource: Bool) -> some View {
        let languages = isSource ? TranslationLanguage.sourceLanguages : TranslationLanguage.concreteLanguages
        let selected = isSource ? appState.sourceLanguage : appState.targetLanguage
        let recent = appState.homeSessionCards.map { isSource ? $0.sourceLanguage : $0.targetLanguage }
        let preferred = languages.filter { $0.isAutoDetect } + [selected] + recent + languages
        var seen = Set<String>()
        let choices = preferred.filter { seen.insert($0.code).inserted }.prefix(8)
        let title = isSource ? appState.sourceHeaderTitle : appState.targetLanguage.displayName

        return Menu {
            Picker(isSource ? "源语言" : "目标语言", selection: Binding(
                get: { isSource ? appState.sourceLanguage : appState.targetLanguage },
                set: { language in
                    if isSource { selectSource(language) } else { selectTarget(language) }
                }
            )) {
                ForEach(choices) { language in
                    Text(language.displayName).tag(language)
                }
            }
            .pickerStyle(.inline)
            Button("更多语言…") { showLanguages(isSource) }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(isSource ? Color.primary : TersoTheme.accent)
            .frame(minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(isSource ? "源语言：\(title)" : "目标语言：\(title)")
        .accessibilityIdentifier(isSource ? "terso.sourceLanguageButton" : "terso.targetLanguageButton")
    }
}

// MARK: - Stacked Session Card Row

private struct HomeSessionCardView: View {
    let card: HomeSessionCard
    @Bindable var appState: AppState
    let onReopen: () -> Void
    let onFullScreen: () -> Void

    @State private var copied = false

    var body: some View {
        let speakID = "session.\(card.id.uuidString)"
        let speaking = appState.speechSynthesizer.speakingIdentifier == speakID

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(card.sourceLanguage.shortName) → \(card.targetLanguage.shortName)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if let engine = card.engineLabel, !engine.isEmpty {
                    Text(engine)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(card.sourceText)
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(card.translatedText)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(TersoTheme.accent)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let pron = card.pronunciation, !pron.isEmpty {
                    Text(pron)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                onReopen()
            }

            Divider()

            HStack(spacing: 2) {
                Button {
                    appState.speechSynthesizer.toggleSpeak(
                        card.translatedText,
                        language: card.targetLanguage,
                        identifier: speakID
                    )
                } label: {
                    Image(systemName: speaking ? "stop.fill" : "speaker.wave.2")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(speaking ? "停止" : "朗读")

                Button {
                    UIPasteboard.general.string = card.translatedText
                    appState.showToast("已复制")
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.2))
                        copied = false
                    }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 14))
                        .foregroundStyle(copied ? TersoTheme.accent : .secondary)
                        .frame(width: 32, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("复制")

                Button {
                    appState.toggleFavoriteSessionCard(card)
                } label: {
                    Image(systemName: card.isFavorite ? "star.fill" : "star")
                        .font(.system(size: 14))
                        .foregroundStyle(card.isFavorite ? TersoTheme.favoriteGold : .secondary)
                        .frame(width: 32, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(card.isFavorite ? "取消收藏" : "收藏")

                Button {
                    onFullScreen()
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("全屏")

                Spacer()

                Button {
                    onReopen()
                } label: {
                    Image(systemName: "arrow.up.left")
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重新编辑")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
    }
}
