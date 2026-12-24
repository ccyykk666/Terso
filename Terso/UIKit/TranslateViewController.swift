import SwiftUI
import UIKit

/// Minimal Apple Translate-inspired Home screen (v3.2):
/// Compact unified bilingual card, Return key starts a new translation while older cards slide smoothly downward,
/// bidirectional localized keyboard switching, Apple HIG spring animations with Reduce Motion support.
final class TranslateViewController: UIViewController {
    private let appState: AppState
    private let observer = StateObserver()
    private let sourceTextView = LocalizedTextView()
    private let targetTextView = LocalizedTextView()
    private var presentedFullScreen = false

    private lazy var settingsItem: UIBarButtonItem = {
        let item = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis"),
            style: .plain,
            target: self,
            action: #selector(openSettingsTapped)
        )
        item.accessibilityLabel = "设置"
        item.accessibilityIdentifier = "terso.settingsButton"
        return item
    }()

    private lazy var doneItem: UIBarButtonItem = {
        let item = UIBarButtonItem(
            title: "完成",
            style: .prominent,
            target: self,
            action: #selector(dismissKeyboardTapped)
        )
        item.accessibilityIdentifier = "terso.doneEditingButton"
        return item
    }()

    init(appState: AppState) {
        self.appState = appState
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.title = "翻译"
        navigationItem.largeTitleDisplayMode = .always
        view.backgroundColor = .systemGroupedBackground
        navigationItem.rightBarButtonItem = settingsItem

        configureEditors()

        let host = UIHostingController(rootView: TranslateHomeCanvas(
            appState: appState,
            sourceTextView: sourceTextView,
            targetTextView: targetTextView,
            selectSource: { [weak self] in self?.selectSourceLanguage($0) },
            selectTarget: { [weak self] in self?.selectTargetLanguage($0) },
            showLanguages: { [weak self] in self?.presentLanguagePicker(isSource: $0) },
            onSwap: { [weak self] in self?.handleSwapLanguages() },
            onCommitNewTurn: { [weak self] in self?.commitAndFocusNewTurn(keepKeyboard: true) },
            onPresentFullScreen: { [weak self] src, dst, text, pron in
                self?.presentFullScreen(source: src, target: dst, translatedText: text, pronunciation: pron)
            }
        ))
        host.view.backgroundColor = .systemGroupedBackground
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        host.didMove(toParent: self)
        observer.start { [weak self] in self?.syncUI() }
    }

    private func configureEditors() {
        let primaryFont = UIFont.systemFont(ofSize: 24, weight: .semibold)

        sourceTextView.delegate = self
        sourceTextView.font = primaryFont
        sourceTextView.textColor = .label
        sourceTextView.placeholderColor = .tertiaryLabel
        sourceTextView.returnKeyType = .default
        sourceTextView.minHeight = 52
        sourceTextView.maxHeight = 156
        sourceTextView.placeholderText = appState.sourceLanguage.inputPlaceholder
        sourceTextView.accessibilityIdentifier = "terso.sourceTextInput"
        sourceTextView.onActiveKeyboardModeChange = { [weak self] primary in
            self?.appState.activeKeyboardPrimaryLanguage = primary
        }

        targetTextView.delegate = self
        targetTextView.font = primaryFont
        targetTextView.textColor = TersoTheme.uiAccent
        targetTextView.tintColor = TersoTheme.uiAccent
        targetTextView.placeholderColor = TersoTheme.uiTargetPlaceholder
        targetTextView.returnKeyType = .default
        targetTextView.minHeight = 52
        targetTextView.maxHeight = 156
        targetTextView.placeholderText = appState.targetLanguage.inputPlaceholder
        targetTextView.accessibilityIdentifier = "terso.targetTextInput"
        targetTextView.onActiveKeyboardModeChange = { [weak self] primary in
            self?.appState.activeKeyboardPrimaryLanguage = primary
        }
    }

    private func selectSourceLanguage(_ language: TranslationLanguage) {
        appState.selectSourceLanguage(language)
        sourceTextView.placeholderText = language.inputPlaceholder
        guard appState.autoSwitchKeyboard else { return }
        sourceTextView.autoSwitchKeyboardEnabled = true
        sourceTextView.locale = appState.effectiveKeyboardLocale
        sourceTextView.becomeFirstResponder()
    }

    private func selectTargetLanguage(_ language: TranslationLanguage) {
        appState.selectTargetLanguage(language)
        targetTextView.placeholderText = language.inputPlaceholder
        guard appState.autoSwitchKeyboard else { return }
        targetTextView.autoSwitchKeyboardEnabled = true
        targetTextView.locale = appState.effectiveTargetKeyboardLocale
        if targetTextView.isFirstResponder {
            targetTextView.reloadInputViews()
        }
    }

    private func handleSwapLanguages() {
        let wasSourceFocused = sourceTextView.isFirstResponder
        let wasTargetFocused = targetTextView.isFirstResponder
        appState.swapLanguages()
        syncEditorConfigs()
        if wasSourceFocused {
            sourceTextView.reloadInputViews()
        } else if wasTargetFocused {
            targetTextView.reloadInputViews()
        }
    }

    private func commitAndFocusNewTurn(keepKeyboard: Bool, preferredEditor: LocalizedTextView? = nil) {
        let committed = appState.commitActiveTranslationToFeed()
        guard committed else { return }
        sourceTextView.text = ""
        targetTextView.text = ""
        sourceTextView.updatePlaceholderVisibility()
        targetTextView.updatePlaceholderVisibility()
        sourceTextView.updateScrollAndHeight()
        targetTextView.updateScrollAndHeight()
        syncEditorConfigs()
        if keepKeyboard {
            let editor = preferredEditor ?? sourceTextView
            editor.becomeFirstResponder()
            editor.reloadInputViews()
        }
    }

    private func handleReturnKey(in textView: UITextView) {
        let hasSource = !appState.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasOutput = !appState.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        if hasSource && hasOutput && !appState.isTranslating && appState.currentFailure == nil {
            let preferred = (textView === targetTextView) ? targetTextView : sourceTextView
            commitAndFocusNewTurn(keepKeyboard: true, preferredEditor: preferred)
            return
        }

        let currentRaw = (textView.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !currentRaw.isEmpty {
            appState.triggerTranslation(immediate: true)
        } else {
            textView.resignFirstResponder()
        }
    }

    private func syncEditorConfigs() {
        sourceTextView.autoSwitchKeyboardEnabled = appState.autoSwitchKeyboard
        sourceTextView.locale = appState.effectiveKeyboardLocale
        sourceTextView.placeholderText = appState.sourceLanguage.inputPlaceholder
        let srcFontSize: CGFloat = appState.sourceText.count > 80 ? 19 : 24
        let srcWeight: UIFont.Weight = appState.sourceText.count > 80 ? .regular : .semibold
        if sourceTextView.font?.pointSize != srcFontSize {
            sourceTextView.font = .systemFont(ofSize: srcFontSize, weight: srcWeight)
        }

        targetTextView.autoSwitchKeyboardEnabled = appState.autoSwitchKeyboard
        targetTextView.locale = appState.effectiveTargetKeyboardLocale
        targetTextView.placeholderText = appState.targetLanguage.inputPlaceholder
        let dstFontSize: CGFloat = appState.translatedText.count > 80 ? 19 : 24
        let dstWeight: UIFont.Weight = appState.translatedText.count > 80 ? .regular : .semibold
        if targetTextView.font?.pointSize != dstFontSize {
            targetTextView.font = .systemFont(ofSize: dstFontSize, weight: dstWeight)
        }
    }

    private func syncUI() {
        syncEditorConfigs()

        if appState.speechRecognizer.permissionDenied, presentedViewController == nil {
            appState.speechRecognizer.permissionDenied = false
            presentPermissionAlert(
                title: "需要麦克风与语音识别权限",
                cancelTitle: "输入文字",
                onCancel: { [weak self] in self?.sourceTextView.becomeFirstResponder() }
            )
        }

        if appState.isFullScreenPresented, !presentedFullScreen, presentedViewController == nil {
            presentFullScreen(
                source: appState.effectiveSourceLanguage,
                target: appState.targetLanguage,
                translatedText: appState.activeOutputText,
                pronunciation: appState.pronunciation
            )
        }
    }

    private func presentFullScreen(
        source: TranslationLanguage,
        target: TranslationLanguage,
        translatedText: String,
        pronunciation: String?
    ) {
        guard !presentedFullScreen, presentedViewController == nil else { return }
        presentedFullScreen = true
        let fullVC = FullScreenTranslationViewController(
            sourceLanguage: source,
            targetLanguage: target,
            translatedText: translatedText,
            pronunciation: pronunciation,
            speechSynthesizer: appState.speechSynthesizer,
            onCopy: { [weak self] in
                UIPasteboard.general.string = translatedText
                self?.appState.showToast("已复制")
            }
        )
        fullVC.isModalInPresentation = false
        present(fullVC, animated: true) { [weak self] in
            self?.appState.isFullScreenPresented = false
            self?.presentedFullScreen = false
        }
    }

    private func presentLanguagePicker(isSource: Bool) {
        let picker = LanguagePickerViewController(
            title: isSource ? "源语言" : "目标语言",
            languages: isSource ? TranslationLanguage.sourceLanguages : TranslationLanguage.concreteLanguages,
            selected: isSource ? appState.sourceLanguage : appState.targetLanguage
        ) { [weak self] selected in
            if isSource {
                self?.selectSourceLanguage(selected)
            } else {
                self?.selectTargetLanguage(selected)
            }
        }
        let nav = UINavigationController(rootViewController: picker)
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        present(nav, animated: true)
    }

    private func presentPermissionAlert(title: String, cancelTitle: String, onCancel: (() -> Void)? = nil) {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "系统设置", style: .default) { [weak self] _ in
            self?.appState.openSystemSettings()
        })
        alert.addAction(UIAlertAction(title: cancelTitle, style: .cancel) { _ in
            onCancel?()
        })
        present(alert, animated: true)
    }

    @objc private func openSettingsTapped() {
        view.endEditing(true)
        appState.shouldOpenAddModelInSettings = false
        appState.isSettingsPresented = true
    }

    @objc private func dismissKeyboardTapped() {
        view.endEditing(true)
    }
}

extension TranslateViewController: UITextViewDelegate {
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        // Never intercept Return while CJK/Japanese IME composition is active.
        guard text == "\n", textView.markedTextRange == nil else {
            return true
        }
        handleReturnKey(in: textView)
        return false
    }

    func textViewDidChange(_ textView: UITextView) {
        if textView === sourceTextView {
            appState.handleSourceTextChanged(textView.text ?? "")
            sourceTextView.updatePlaceholderVisibility()
            sourceTextView.updateScrollAndHeight()
        } else if textView === targetTextView {
            appState.handleTargetTextChanged(textView.text ?? "")
            targetTextView.updatePlaceholderVisibility()
            targetTextView.updateScrollAndHeight()
        }
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        appState.isSourceFocused = true
        // Focus alone must not change which side copy and speech use.
        if appState.sourceText.isEmpty && appState.translatedText.isEmpty {
            appState.activeInputSide = textView === targetTextView ? .target : .source
        }
        appState.activeKeyboardPrimaryLanguage = textView.textInputMode?.primaryLanguage
        navigationItem.rightBarButtonItem = doneItem
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        if !sourceTextView.isFirstResponder && !targetTextView.isFirstResponder {
            appState.isSourceFocused = false
            navigationItem.rightBarButtonItem = settingsItem
        }
    }
}

// MARK: - SwiftUI Bilingual Unified Card + Stacked Session Feed

private struct LocalizedEditorWrapper: UIViewRepresentable {
    let textView: LocalizedTextView
    let text: String

    func makeUIView(context: Context) -> LocalizedTextView { textView }

    func updateUIView(_ view: LocalizedTextView, context: Context) {
        if view.markedTextRange == nil, view.text != text {
            view.text = text
            view.updatePlaceholderVisibility()
            view.updateScrollAndHeight()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: LocalizedTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: min(uiView.maxHeight, max(uiView.minHeight, height)))
    }
}

private struct TranslateHomeCanvas: View {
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

                if let message = appState.toastMessage {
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

    private var bilingualCard: some View {
        VStack(spacing: 0) {
            sourceSection
            dividerWithSwapButton
            targetSection
        }
        .background(
            RoundedRectangle(cornerRadius: TersoTheme.mainCardRadius, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
    }

    // MARK: - Top Half (Source)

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
                LocalizedEditorWrapper(textView: sourceTextView, text: appState.sourceText)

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
                .frame(height: 0.5)
                .padding(.horizontal, 16)

            Button {
                TersoHaptics.light()
                withAnimation(reduceMotion ? .easeInOut(duration: 0.18) : .spring(duration: 0.36, bounce: 0.22)) {
                    swapRotation += 180
                }
                onSwap()
            } label: {
                Image(systemName: "arrow.up.arrow.down")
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
        .frame(height: 36)
    }

    // MARK: - Bottom Half (Target)

    private var targetSection: some View {
        let recording = appState.speechRecognizer.isRecording && appState.speechRecognizer.activeTag == "home.target"
        let hasOutput = !appState.activeOutputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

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
                    LocalizedEditorWrapper(textView: targetTextView, text: appState.translatedText)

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
                .accessibilityIdentifier("terso.targetMicButton")
            }

            if hasOutput && !appState.isTranslating && appState.currentFailure == nil {
                Divider()
                    .padding(.top, 2)
                translationToolbar
                    .transition(.opacity)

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
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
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
                    appState.isFullScreenPresented = true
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
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 11, weight: .semibold))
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
