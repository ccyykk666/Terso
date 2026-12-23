import PhotosUI
import SwiftUI
import UIKit

/// UIKit owns keyboard focus and modal presentations. SwiftUI lays out the native controls.
final class TranslateViewController: UIViewController {
    private let appState: AppState
    private let observer = StateObserver()
    private let sourceTextView = LocalizedTextView()
    private var presentedFullScreen = false
    private lazy var settingsItem: UIBarButtonItem = {
        let item = UIBarButtonItem(image: UIImage(systemName: "gearshape"), style: .plain,
                                   target: self, action: #selector(openSettingsTapped))
        item.accessibilityLabel = "设置"
        item.accessibilityIdentifier = "terso.settingsButton"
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
        navigationItem.title = "Terso"
        navigationItem.largeTitleDisplayMode = .always
        view.backgroundColor = .systemBackground
        navigationItem.rightBarButtonItem = settingsItem

        sourceTextView.delegate = self
        sourceTextView.font = .preferredFont(forTextStyle: .title2)
        sourceTextView.placeholderText = "输入文本"
        sourceTextView.accessibilityIdentifier = "terso.sourceTextInput"
        sourceTextView.onActiveKeyboardModeChange = { [weak self] primary in
            self?.appState.activeKeyboardPrimaryLanguage = primary
        }

        let host = UIHostingController(rootView: TranslateCanvas(
            appState: appState,
            sourceTextView: sourceTextView,
            selectSource: { [weak self] in self?.selectSourceLanguage($0) },
            showLanguages: { [weak self] in self?.presentLanguagePicker(isSource: $0) },
            showImagePicker: { [weak self] in self?.presentCameraOrPhotos(preferCamera: $0) }
        ))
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

    private func selectSourceLanguage(_ language: TranslationLanguage) {
        appState.selectSourceLanguage(language)
        guard appState.autoSwitchKeyboard else { return }
        // Install the new locale before requesting a keyboard, even for an unfocused editor.
        sourceTextView.autoSwitchKeyboardEnabled = true
        sourceTextView.locale = appState.effectiveKeyboardLocale
        sourceTextView.becomeFirstResponder()
    }

    private func syncUI() {
        sourceTextView.autoSwitchKeyboardEnabled = appState.autoSwitchKeyboard
        sourceTextView.locale = appState.effectiveKeyboardLocale

        // Speech permission alert
        if appState.speechRecognizer.permissionDenied, presentedViewController == nil {
            appState.speechRecognizer.permissionDenied = false
            presentPermissionAlert(
                title: "需要麦克风与语音识别权限",
                cancelTitle: "输入文字",
                onCancel: { [weak self] in self?.sourceTextView.becomeFirstResponder() }
            )
        }

        // Full screen presentation
        if appState.isFullScreenPresented, !presentedFullScreen, presentedViewController == nil {
            presentedFullScreen = true
            let fullVC = FullScreenTranslationViewController(
                sourceLanguage: appState.effectiveSourceLanguage,
                targetLanguage: appState.targetLanguage,
                translatedText: appState.translatedText,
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
                self?.appState.selectTargetLanguage(selected)
            }
        }
        let nav = UINavigationController(rootViewController: picker)
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        present(nav, animated: true)
    }

    private func presentCameraOrPhotos(preferCamera: Bool) {
        if preferCamera, UIImagePickerController.isSourceTypeAvailable(.camera) {
            let picker = UIImagePickerController()
            picker.sourceType = .camera
            picker.delegate = self
            present(picker, animated: true)
        } else {
            var config = PHPickerConfiguration()
            config.selectionLimit = 1
            config.filter = .images
            let picker = PHPickerViewController(configuration: config)
            picker.delegate = self
            present(picker, animated: true)
        }
    }

    private func recognizeText(from image: UIImage) {
        appState.isOCRRecognizing = true
        Task {
            let recognized = await VisionOCRService.recognizeText(from: image)
            appState.isOCRRecognizing = false
            if let recognized, !recognized.isEmpty {
                appState.handleSourceTextChanged(recognized)
                appState.triggerTranslation(immediate: true)
            } else {
                appState.showToast("未识别到文字")
            }
        }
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

    // MARK: - Actions

    @objc private func openSettingsTapped() {
        appState.shouldOpenAddModelInSettings = false
        appState.isSettingsPresented = true
    }
}

extension TranslateViewController: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) {
        appState.handleSourceTextChanged(textView.text ?? "")
        sourceTextView.updatePlaceholderVisibility()
        sourceTextView.updateScrollAndHeight()
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        appState.isSourceFocused = true
        appState.activeKeyboardPrimaryLanguage = textView.textInputMode?.primaryLanguage
        let done = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(dismissKeyboardTapped))
        navigationItem.rightBarButtonItems = [done, settingsItem]
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        appState.isSourceFocused = false
        navigationItem.rightBarButtonItems = [settingsItem]
    }

    @objc private func dismissKeyboardTapped() {
        sourceTextView.resignFirstResponder()
    }
}

// MARK: - Camera & Photos Delegates

extension TranslateViewController: UIImagePickerControllerDelegate, UINavigationControllerDelegate, PHPickerViewControllerDelegate {
    func imagePickerController(
        _ picker: UIImagePickerController,
        didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
        picker.dismiss(animated: true)
        if let image = info[.originalImage] as? UIImage {
            recognizeText(from: image)
        }
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider,
              provider.canLoadObject(ofClass: UIImage.self)
        else { return }
        provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
            guard let image = object as? UIImage else { return }
            Task { @MainActor in
                self?.recognizeText(from: image)
            }
        }
    }
}

private struct SourceEditor: UIViewRepresentable {
    let textView: LocalizedTextView
    let text: String

    func makeUIView(context: Context) -> LocalizedTextView { textView }

    func updateUIView(_ view: LocalizedTextView, context: Context) {
        // Don't interrupt marked text or reset the insertion point while typing.
        if view.text != text { view.text = text }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: LocalizedTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: min(uiView.maxHeight, max(uiView.minHeight, height)))
    }
}

private struct TranslateCanvas: View {
    let appState: AppState
    let sourceTextView: LocalizedTextView
    let selectSource: (TranslationLanguage) -> Void
    let showLanguages: (Bool) -> Void
    let showImagePicker: (Bool) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading) {
                HStack {
                    languageMenu(source: true)
                    Button("互换语言", systemImage: "arrow.left.arrow.right") { appState.swapLanguages() }
                        .labelStyle(.iconOnly)
                        .accessibilityValue("当前为\(appState.sourceHeaderTitle)翻译为\(appState.targetLanguage.displayName)")
                        .accessibilityIdentifier("terso.swapLanguageButton")
                    languageMenu(source: false)
                }
                .controlSize(.large)
                .buttonStyle(.borderless)

                Picker("翻译引擎", selection: Binding(
                    get: { appState.selectedEngine }, set: { appState.selectEngine($0) }
                )) {
                    ForEach(TranslationEngine.allCases) { engine in
                        Text(engine.displayName).tag(engine)
                            .accessibilityIdentifier("terso.engine.\(engine.rawValue)")
                    }
                }
                .pickerStyle(.segmented)
                .padding(.bottom)

                #if DEBUG
                if appState.isUsingDebugFixtureOutput {
                    Label("模拟器演示", systemImage: "wrench.and.screwdriver")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                #endif

                HStack(alignment: .top) {
                    SourceEditor(textView: sourceTextView, text: appState.sourceText)
                    if !appState.sourceText.isEmpty {
                        Button("清空", systemImage: "xmark.circle.fill") { appState.clearSource() }
                            .labelStyle(.iconOnly)
                            .tint(Color.secondary)
                            .accessibilityIdentifier("terso.clearSourceButton")
                    }
                }
                if let keyboard = appState.keyboardToastText, appState.autoSwitchKeyboard {
                    Label(keyboard, systemImage: "keyboard")
                        .font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("terso.keyboardBadge")
                }
                sourceActions
                Divider().padding(.vertical)
                TranslationResult(appState: appState)
                if let message = appState.toastMessage {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal)
            .padding(.bottom)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func languageMenu(source: Bool) -> some View {
        let languages = source ? TranslationLanguage.sourceLanguages : TranslationLanguage.concreteLanguages
        let selected = source ? appState.sourceLanguage : appState.targetLanguage
        let quick = Array(languages.prefix(8))
        let choices = quick.contains(selected) ? quick : quick + [selected]
        let title = source ? appState.sourceHeaderTitle : appState.targetLanguage.displayName
        return Menu {
            Picker(source ? "源语言" : "目标语言", selection: Binding(
                get: { source ? appState.sourceLanguage : appState.targetLanguage },
                set: { language in
                    if source { selectSource(language) } else { appState.selectTargetLanguage(language) }
                }
            )) {
                ForEach(choices) { language in
                    Text(language.displayName).tag(language)
                }
            }
            .pickerStyle(.inline)
            Button("更多语言…") { showLanguages(source) }
        } label: {
            Text(title).frame(maxWidth: .infinity, minHeight: 44)
        }
        .menuIndicator(.visible)
        .accessibilityLabel(source ? "源语言：\(title)" : "目标语言：\(title)")
        .accessibilityIdentifier(source ? "terso.sourceLanguageButton" : "terso.targetLanguageButton")
    }

    private var sourceActions: some View {
        let recording = appState.speechRecognizer.isRecording && appState.speechRecognizer.activeTag == "canvas"
        let speaking = appState.speechSynthesizer.speakingIdentifier == "canvas.source"
        return HStack {
            if appState.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button("粘贴", systemImage: "doc.on.clipboard") { appState.pasteFromClipboard() }
                    .accessibilityIdentifier("terso.pasteButton")
            } else {
                Button(speaking ? "停止" : "朗读", systemImage: speaking ? "stop.fill" : "speaker.wave.2") {
                    appState.speechSynthesizer.toggleSpeak(
                        appState.sourceText, language: appState.effectiveSourceLanguage, identifier: "canvas.source"
                    )
                }
            }
            Spacer()
            if appState.isOCRRecognizing {
                ProgressView("识别中…")
            } else if recording {
                Text("聆听中…").foregroundStyle(.secondary)
            }
            Button(recording ? "停止" : "语音", systemImage: recording ? "stop.fill" : "mic") {
                if recording {
                    appState.speechRecognizer.stopRecording()
                } else {
                    let locale = appState.effectiveSourceLanguage.locale ?? Locale(identifier: "zh-Hans")
                    appState.speechRecognizer.toggleRecording(locale: locale, tag: "canvas") { [weak state = appState] text in
                        state?.handleSourceTextChanged(text)
                    }
                }
            }
            .labelStyle(.iconOnly)
            Menu("取字", systemImage: "camera.viewfinder") {
                Button("拍照", systemImage: "camera") { showImagePicker(true) }
                Button("相册", systemImage: "photo.on.rectangle") { showImagePicker(false) }
            }
            .labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)
        .controlSize(.large)
    }
}

private struct TranslationResult: View {
    @Bindable var appState: AppState

    private var debugFixtureActive: Bool {
        #if DEBUG
        return appState.debugFixtureEnabled
        #else
        return false
        #endif
    }

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text(appState.targetLanguage.displayName).font(.headline).foregroundStyle(.secondary)
                Spacer()
                if appState.isTranslating {
                    Button("停止") { appState.cancelActiveTranslation(silent: true) }
                } else if !appState.translatedText.isEmpty {
                    let speaking = appState.speechSynthesizer.speakingIdentifier == "canvas.target"
                    Button(speaking ? "停止" : "朗读", systemImage: speaking ? "stop.fill" : "speaker.wave.2") {
                        appState.speechSynthesizer.toggleSpeak(
                            appState.translatedText, language: appState.targetLanguage, identifier: "canvas.target"
                        )
                    }
                    .labelStyle(.iconOnly)
                }
            }
            outputBody
            if !appState.translatedText.isEmpty {
                if !appState.isTranslating { actions }
                if appState.selectedEngine == .customModel || appState.isUsingDebugFixtureOutput {
                    Picker("语气", selection: Binding(
                        get: { appState.selectedTone }, set: { appState.selectTone($0) }
                    )) {
                        ForEach(TranslationTone.allCases) { tone in
                            Text(tone.displayName).tag(tone)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.vertical)
                }
                if appState.includeUsageNote, let note = appState.usageNote, !note.isEmpty {
                    DisclosureGroup("表达说明", isExpanded: $appState.isUsageNoteExpanded) {
                        Text(note).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var outputBody: some View {
        if let failure = appState.currentFailure {
            failureView(failure)
        } else if appState.selectedEngine == .customModel && appState.activeModelProfile == nil {
            unconfiguredView
        } else if appState.selectedEngine == .appleIntelligence && !appState.appleIntelligenceAvailability.isAvailable && !debugFixtureActive {
            appleUnavailableView(appState.appleIntelligenceAvailability)
        } else if appState.isTranslating && appState.translatedText.isEmpty {
            ProgressView("翻译中…")
        } else if !appState.translatedText.isEmpty {
            Text(appState.translatedText).font(.title2).textSelection(.enabled)
            if let pronunciation = appState.pronunciation, !pronunciation.isEmpty {
                Text(pronunciation).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
            }
        } else {
            Text("译文").font(.title2).foregroundStyle(.tertiary)
        }
    }

    private var systemTranslationButton: some View {
        Button("系统翻译") { appState.selectEngine(.systemTranslation) }
    }

    private var unconfiguredView: some View {
        VStack(alignment: .leading) {
            Label("未配置模型", systemImage: "key")
            HStack {
                Button("配置") { appState.openModelConfigurationFromCanvas() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("terso.goConfigureModelButton")
                systemTranslationButton
            }
        }
    }

    private func appleUnavailableView(_ status: AppleIntelligenceAvailability) -> some View {
        VStack(alignment: .leading) {
            Label(status.unavailableTitle, systemImage: "sparkles")
            HStack {
                if status == .notEnabled {
                    Button("系统设置") { appState.openSystemSettings() }.buttonStyle(.borderedProminent)
                }
                systemTranslationButton
            }
        }
    }

    @ViewBuilder
    private func failureView(_ failure: TranslationFailure) -> some View {
        switch failure {
        case .unconfiguredCustomModel:
            unconfiguredView
        case .appleIntelligenceUnavailable(let status):
            appleUnavailableView(status)
        default:
            Label(failure.errorDescription ?? "翻译失败", systemImage: "exclamationmark.triangle")
            HStack {
                Button("重试") { appState.triggerTranslation(immediate: true) }.buttonStyle(.borderedProminent)
                if appState.selectedEngine == .customModel {
                    Button("配置") {
                        appState.shouldOpenAddModelInSettings = false
                        appState.isSettingsPresented = true
                    }
                }
                if appState.selectedEngine != .systemTranslation { systemTranslationButton }
            }
        }
    }

    private var actions: some View {
        HStack {
            Button("复制", systemImage: "doc.on.doc") { appState.copyTranslation() }
            Button(appState.isCurrentFavorite ? "已收藏" : "收藏", systemImage: appState.isCurrentFavorite ? "star.fill" : "star") {
                appState.toggleFavoriteCurrent()
            }
            .accessibilityIdentifier("terso.favoriteButton")
            Button("全屏", systemImage: "arrow.up.left.and.arrow.down.right") {
                appState.isFullScreenPresented = true
            }
            .accessibilityIdentifier("terso.fullScreenButton")
            Spacer()
            Button("重译", systemImage: "arrow.clockwise") { appState.triggerTranslation(immediate: true) }
        }
        .buttonStyle(.borderless)
        .controlSize(.large)
        .labelStyle(.iconOnly)
    }
}
