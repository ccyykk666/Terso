import SwiftUI

struct TranslateScreen: View {
    @Bindable var appState: AppState
    @State private var source = LocalizedTextView()
    @State private var target = LocalizedTextView()
    @State private var history = false
    @State private var picker: LanguageSide?
    @State private var preview: TranslationPreview?

    var body: some View {
        TranslateHomeCanvas(
            appState: appState, sourceTextView: source, targetTextView: target,
            selectSource: { language in
                appState.selectSourceLanguage(language)
                if appState.autoSwitchKeyboard { source.becomeFirstResponder() }
            },
            selectTarget: appState.selectTargetLanguage,
            showLanguages: { picker = $0 ? .source : .target },
            onSwap: appState.swapLanguages,
            onCommitNewTurn: {
                let editor = target.isFirstResponder ? target : source
                if appState.commitActiveTranslationToFeed() { editor.becomeFirstResponder() }
            },
            onPresentFullScreen: { preview = TranslationPreview(from: $0, to: $1, text: $2, note: $3) }
        )
        .navigationTitle("翻译")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("收藏与历史", systemImage: "list.bullet") { history = true }
                    .tint(.primary)
            }
            ToolbarItem(placement: .topBarTrailing) {
                if appState.isSourceFocused {
                    Button("完成", systemImage: "keyboard.chevron.compact.down") {
                        source.resignFirstResponder()
                        target.resignFirstResponder()
                    }
                } else {
                    Menu("更多", systemImage: "ellipsis") {
                        if appState.sourceText.isEmpty && appState.translatedText.isEmpty {
                            PasteButton(payloadType: String.self) { values in
                                if let text = values.first { appState.pasteSource(text) }
                            }
                        }
                        if !appState.activeOutputText.isEmpty && !appState.isTranslating {
                            Section {
                                ShareLink(item: appState.activeOutputText)
                                if appState.includeUsageNote, let note = appState.usageNote, !note.isEmpty {
                                    Toggle("显示本句说明", isOn: $appState.isUsageNoteExpanded)
                                }
                                Button("清空", systemImage: "trash", role: .destructive) { appState.clearSource() }
                            } header: { Text(appState.lastUsedEngineLabel ?? "译文") }
                        }
                        Toggle("自动切换键盘", isOn: $appState.autoSwitchKeyboard)
                        Toggle("表达说明", isOn: $appState.includeUsageNote)
                        SettingsButton(state: appState)
                    }.tint(.primary)
                }
            }
        }
        .sheet(isPresented: $history) {
            NavigationStack { HistoryScreen(state: appState) }
        }
        .sheet(item: $picker) { side in
            LanguageList(side: side, state: appState)
                .presentationDetents([.medium, .large])
        }
        .fullScreenCover(item: $preview) { item in
            TranslationDisplay(item: item, state: appState)
        }
    }
}

enum LanguageSide: String, Identifiable {
    case source, target
    var id: String { rawValue }
}

private struct LanguageList: View {
    let side: LanguageSide
    let state: AppState
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let source = side == .source
        let options = source ? TranslationLanguage.sourceLanguages : TranslationLanguage.concreteLanguages
        let selected = source ? state.sourceLanguage : state.targetLanguage
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = options.filter { term.isEmpty || $0.matchesSearch(term) }
        NavigationStack {
            List(matches) { language in
                Button {
                    dismiss()
                    if language != selected {
                        if source { state.selectSourceLanguage(language) }
                        else { state.selectTargetLanguage(language) }
                    }
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(language.displayName).foregroundStyle(.primary)
                            if !language.isAutoDetect {
                                Text(language.englishName).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if selected == language { Image(systemName: "checkmark").foregroundStyle(.tint) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected == language ? .isSelected : [])
            }
            .overlay { if matches.isEmpty { ContentUnavailableView.search(text: term) } }
            .navigationTitle(source ? "源语言" : "目标语言")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "搜索语言")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}

private struct TranslationPreview: Identifiable {
    let id = UUID()
    let from: TranslationLanguage
    let to: TranslationLanguage
    let text: String
    let note: String?
}

private struct TranslationDisplay: View {
    let item: TranslationPreview
    let state: AppState
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric private var size: CGFloat = 44

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    Text(item.text).font(.system(size: size, weight: .semibold))
                    if let note = item.note { Text(note).font(.title2).foregroundStyle(.secondary) }
                }
                .padding(24)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .containerRelativeFrame(.horizontal)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .navigationTitle("\(item.from.shortName) → \(item.to.shortName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭", systemImage: "xmark") { dismiss() }
                        .accessibilityIdentifier("terso.closeFullScreenButton")
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    let playing = state.speechSynthesizer.speakingIdentifier == "display"
                    Button(playing ? "停止" : "朗读", systemImage: playing ? "stop.fill" : "speaker.wave.2") {
                        state.speechSynthesizer.toggleSpeak(item.text, language: item.to, identifier: "display")
                    }
                    Spacer()
                    Button("复制", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = item.text
                        state.showToast("已复制")
                    }
                    ShareLink(item: item.text)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let message = state.toastMessage { Text(message).font(.callout) }
            }
        }
    }
}
