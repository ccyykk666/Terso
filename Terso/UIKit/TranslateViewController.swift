import SwiftUI
import UIKit

/// Minimal Apple Translate-inspired Home screen (v3):
/// Single unified bilingual card, bidirectional localized keyboard switching,
/// zero home engine selector, zero tone controls, top-right Settings button only.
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
            onSwap: { [weak self] in self?.handleSwapLanguages() }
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
        let primaryFont = UIFont.systemFont(ofSize: 28, weight: .semibold)

        sourceTextView.delegate = self
        sourceTextView.font = primaryFont
        sourceTextView.textColor = .label
        sourceTextView.placeholderColor = .tertiaryLabel
        sourceTextView.minHeight = 96
        sourceTextView.maxHeight = 200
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
        targetTextView.minHeight = 96
        targetTextView.maxHeight = 200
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
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        appState.swapLanguages()
        syncEditorConfigs()
        if wasSourceFocused {
            sourceTextView.reloadInputViews()
        } else if wasTargetFocused {
            targetTextView.reloadInputViews()
        }
    }

    private func syncEditorConfigs() {
        sourceTextView.autoSwitchKeyboardEnabled = appState.autoSwitchKeyboard
        sourceTextView.locale = appState.effectiveKeyboardLocale
        sourceTextView.placeholderText = appState.sourceLanguage.inputPlaceholder
        let srcFontSize: CGFloat = appState.sourceText.count > 80 ? 22 : 28
        let srcWeight: UIFont.Weight = appState.sourceText.count > 80 ? .regular : .semibold
        if sourceTextView.font?.pointSize != srcFontSize {
            sourceTextView.font = .systemFont(ofSize: srcFontSize, weight: srcWeight)
        }

        targetTextView.autoSwitchKeyboardEnabled = appState.autoSwitchKeyboard
        targetTextView.locale = appState.effectiveTargetKeyboardLocale
        targetTextView.placeholderText = appState.targetLanguage.inputPlaceholder
        let dstFontSize: CGFloat = appState.translatedText.count > 80 ? 22 : 28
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
            presentedFullScreen = true
            let fullVC = FullScreenTranslationViewController(
                sourceLanguage: appState.effectiveSourceLanguage,
                targetLanguage: appState.targetLanguage,
                translatedText: appState.activeOutputText,
                pronunciation: appState.pronunciation,
                speechSynthesizer: appState.speechSynthesizer,
                onCopy: { [weak self] in self?.appState.copyTranslation() }
            )
            fullVC.isModalInPresentation = false
            present(fullVC, animated: true) { [weak self] in
                self?.appState.isFullScreenPresented = false
                self?.presentedFullScreen = false
            }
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
        if textView === targetTextView {
            appState.activeInputSide = .target
        } else {
            appState.activeInputSide = .source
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

// MARK: - SwiftUI Bilingual Unified Card

private struct LocalizedEditorWrapper: UIViewRepresentable {
    let textView: LocalizedTextView
    let text: String

    func makeUIView(context: Context) -> LocalizedTextView { textView }

    func updateUIView(_ view: LocalizedTextView, context: Context) {
        // Avoid disturbing active IME marked text while typing.
        if view.markedTextRange == nil, view.text != text {
            view.text = text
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

    @State private var swapRotation: Double = 0
    @State private var justCopied = false

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                bilingualCard

                if let keyboard = appState.keyboardToastText, appState.autoSwitchKeyboard {
                    Label(keyboard, systemImage: "keyboard")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("terso.keyboardBadge")
                }

                if let message = appState.toastMessage {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, TersoTheme.horizontalPadding)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background(Color(uiColor: .systemGroupedBackground))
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
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                languageMenu(isSource: true)
                Spacer()
                if !appState.sourceText.isEmpty || !appState.translatedText.isEmpty {
                    Button("清空", systemImage: "xmark.circle.fill") {
                        appState.clearSource()
                    }
                    .labelStyle(.iconOnly)
                    .font(.body)
                    .foregroundStyle(.tertiary)
                    .frame(minWidth: 36, minHeight: 36)
                    .accessibilityIdentifier("terso.clearSourceButton")
                }
            }

            HStack(alignment: .top, spacing: 10) {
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
                        .font(.system(size: 22, weight: .regular))
                        .foregroundStyle(recording ? Color.red : Color.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(recording ? "停止语音" : "源语言语音输入")
                .accessibilityIdentifier("terso.sourceMicButton")
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 18)
        .frame(minHeight: 168, alignment: .topLeading)
    }

    // MARK: - Center Divider + Swap Button

    private var dividerWithSwapButton: some View {
        ZStack {
            Rectangle()
                .fill(Color(uiColor: .separator))
                .frame(height: 0.5)
                .padding(.horizontal, 20)

            Button {
                withAnimation(.spring(duration: 0.35, bounce: 0.25)) {
                    swapRotation += 180
                }
                onSwap()
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(TersoTheme.accent)
                    .rotationEffect(.degrees(swapRotation))
                    .frame(width: 40, height: 40)
                    .background(
                        Circle()
                            .fill(TersoTheme.swapButtonBackground)
                            .overlay(
                                Circle().stroke(TersoTheme.swapButtonBorder, lineWidth: 0.5)
                            )
                    )
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("互换源语言与目标语言")
            .accessibilityIdentifier("terso.swapLanguageButton")
        }
        .frame(height: 44)
    }

    // MARK: - Bottom Half (Target)

    private var targetSection: some View {
        let recording = appState.speechRecognizer.isRecording && appState.speechRecognizer.activeTag == "home.target"
        let hasOutput = !appState.activeOutputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return VStack(alignment: .leading, spacing: 10) {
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
                }
            }

            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    LocalizedEditorWrapper(textView: targetTextView, text: appState.translatedText)

                    if let pron = appState.pronunciation, !pron.isEmpty {
                        Text(pron)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }

                    if let failure = appState.currentFailure {
                        HStack(spacing: 12) {
                            Text(failure.errorDescription ?? "暂不可译")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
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
                        .padding(.top, 4)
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
                        .font(.system(size: 22, weight: .regular))
                        .foregroundStyle(recording ? Color.red : TersoTheme.accent)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(recording ? "停止语音" : "目标语言语音输入")
                .accessibilityIdentifier("terso.targetMicButton")
            }

            if hasOutput && !appState.isTranslating {
                Divider()
                    .padding(.top, 4)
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
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 18)
        .frame(minHeight: 168, alignment: .topLeading)
    }

    private var translationToolbar: some View {
        let speaking = appState.speechSynthesizer.speakingIdentifier == "home.output"
        let hasNote = appState.includeUsageNote && !(appState.usageNote?.isEmpty ?? true)

        return HStack(spacing: 4) {
            Button {
                appState.speechSynthesizer.toggleSpeak(
                    appState.activeOutputText,
                    language: appState.activeOutputLanguage,
                    identifier: "home.output"
                )
            } label: {
                Image(systemName: speaking ? "stop.fill" : "speaker.wave.2")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(speaking ? "停止" : "朗读")

            Button {
                appState.copyTranslation()
                justCopied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.4))
                    justCopied = false
                }
            } label: {
                Image(systemName: justCopied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 16))
                    .foregroundStyle(justCopied ? TersoTheme.accent : .secondary)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("复制")

            Button {
                appState.toggleFavoriteCurrent()
            } label: {
                Image(systemName: appState.isCurrentFavorite ? "star.fill" : "star")
                    .font(.system(size: 16))
                    .foregroundStyle(appState.isCurrentFavorite ? TersoTheme.favoriteGold : .secondary)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(appState.isCurrentFavorite ? "已收藏" : "收藏")
            .accessibilityIdentifier("terso.favoriteButton")

            Button {
                appState.isFullScreenPresented = true
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("全屏")
            .accessibilityIdentifier("terso.fullScreenButton")

            if hasNote {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        appState.isUsageNoteExpanded.toggle()
                    }
                } label: {
                    Image(systemName: "sparkles")
                        .font(.system(size: 15))
                        .foregroundStyle(appState.isUsageNoteExpanded ? TersoTheme.accent : .secondary)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("表达说明")
            }

            Spacer()

            if let label = appState.lastUsedEngineLabel, !label.isEmpty {
                Text(label)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(.tertiary)
                    .accessibilityIdentifier("terso.engineSourceTag")
            }
        }
        .frame(height: 36)
    }

    private func languageMenu(isSource: Bool) -> some View {
        let languages = isSource ? TranslationLanguage.sourceLanguages : TranslationLanguage.concreteLanguages
        let selected = isSource ? appState.sourceLanguage : appState.targetLanguage
        let quick = Array(languages.prefix(8))
        let choices = quick.contains(selected) ? quick : quick + [selected]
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
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(isSource ? Color.primary : TersoTheme.accent)
            .frame(minHeight: 32, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(isSource ? "源语言：\(title)" : "目标语言：\(title)")
        .accessibilityIdentifier(isSource ? "terso.sourceLanguageButton" : "terso.targetLanguageButton")
    }
}
