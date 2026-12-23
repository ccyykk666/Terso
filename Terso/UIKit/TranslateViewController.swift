import PhotosUI
import SwiftUI
import UIKit

/// Native UIKit Translate screen:
/// - UIKit owns navigation bar, interactive scroll view, native `UIMenu` language bar,
///   direct `LocalizedTextView` (`UITextView`) for automatic keyboard switching, camera/photo pickers,
///   alerts, and toast.
/// - SwiftUI is embedded via `UIHostingController` (`.intrinsicContentSize`) for the animated
///   3-engine segmented pill, live streaming translation output, and collapsible tone/usage note cards.
final class TranslateViewController: UIViewController {
    private let appState: AppState
    private let observer = StateObserver()

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()

    // 1. Language Capsule Bar (UIKit)
    private let languageBar = UIView()
    private let sourceLangButton = UIButton(type: .system)
    private let swapButton = UIButton(type: .system)
    private let targetLangButton = UIButton(type: .system)
    private var swapAngle: CGFloat = 0

    // 2. Engine Selector (Embedded SwiftUI)
    private var engineHost: UIHostingController<EngineSelectorHostView>!

    // 3. Unified Translation Card (UIKit Source + Embedded SwiftUI Output)
    private let mainCard = UIView()
    private let sourceHeaderLabel = UILabel()
    private let keyboardPill = UIView()
    private let keyboardIconView = UIImageView()
    private let keyboardPillLabel = UILabel()
    private let clearSourceButton = UIButton(type: .system)
    private let sourceTextView = LocalizedTextView()

    private let statusInlineRow = UIStackView()
    private let statusSpinner = UIActivityIndicatorView(style: .medium)
    private let statusDot = UIView()
    private let statusLabel = UILabel()
    private let stopListeningButton = UIButton(type: .system)

    // Source bottom bar (empty vs filled)
    private let emptyActionsRow = UIStackView()
    private let pasteButton = UIButton(type: .system)
    private let emptyMicButton = UIButton(type: .system)
    private let emptyOCRButton = UIButton(type: .system)

    private let filledActionsRow = UIStackView()
    private let sourceSpeakButton = UIButton(type: .system)
    private let filledMicButton = UIButton(type: .system)
    private let filledOCRButton = UIButton(type: .system)

    private var outputHost: UIHostingController<TranslateOutputPanelView>!

    // 4. Tone & Collapsible Usage Note (Embedded SwiftUI)
    private var extrasHost: UIHostingController<TranslateExtrasHostView>!

    // Toast
    private let toastContainer = UIView()
    private let toastLabel = UILabel()

    private var isSyncingTextFromState = false
    private var presentedFullScreen = false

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
        view.backgroundColor = TersoTheme.uiPageBackground

        let settingsItem = UIBarButtonItem(
            image: UIImage(systemName: "gearshape"),
            style: .plain,
            target: self,
            action: #selector(openSettingsTapped)
        )
        settingsItem.accessibilityLabel = "设置"
        settingsItem.accessibilityIdentifier = "terso.settingsButton"
        navigationItem.rightBarButtonItem = settingsItem

        setupScrollAndStack()
        setupLanguageBar()
        setupEngineHost()
        setupMainCard()
        setupExtrasHost()
        setupToast()
        bindState()
    }

    // MARK: - View Setup

    private func setupScrollAndStack() {
        scrollView.keyboardDismissMode = .interactive
        scrollView.alwaysBounceVertical = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        contentStack.axis = .vertical
        contentStack.spacing = 12
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 4),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: TersoTheme.horizontalPadding),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -TersoTheme.horizontalPadding),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -44),
        ])
    }

    private func setupLanguageBar() {
        languageBar.backgroundColor = TersoTheme.uiCardSurface
        languageBar.layer.cornerRadius = 24
        languageBar.layer.cornerCurve = .continuous
        languageBar.translatesAutoresizingMaskIntoConstraints = false
        languageBar.heightAnchor.constraint(equalToConstant: 48).isActive = true

        sourceLangButton.showsMenuAsPrimaryAction = true
        sourceLangButton.accessibilityIdentifier = "terso.sourceLanguageButton"

        targetLangButton.showsMenuAsPrimaryAction = true
        targetLangButton.accessibilityIdentifier = "terso.targetLanguageButton"

        var swapConfig = UIButton.Configuration.filled()
        swapConfig.image = UIImage(
            systemName: "arrow.left.arrow.right",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        )
        swapConfig.baseBackgroundColor = TersoTheme.uiNestedSurface
        swapConfig.baseForegroundColor = .label
        swapConfig.cornerStyle = .capsule
        swapButton.configuration = swapConfig
        swapButton.accessibilityLabel = "互换语言"
        swapButton.accessibilityIdentifier = "terso.swapLanguageButton"
        swapButton.addTarget(self, action: #selector(swapLanguagesTapped), for: .touchUpInside)
        swapButton.translatesAutoresizingMaskIntoConstraints = false

        let row = UIStackView(arrangedSubviews: [sourceLangButton, swapButton, targetLangButton])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        languageBar.addSubview(row)

        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: languageBar.topAnchor, constant: 2),
            row.bottomAnchor.constraint(equalTo: languageBar.bottomAnchor, constant: -2),
            row.leadingAnchor.constraint(equalTo: languageBar.leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: languageBar.trailingAnchor, constant: -8),

            swapButton.widthAnchor.constraint(equalToConstant: 36),
            swapButton.heightAnchor.constraint(equalToConstant: 36),
            sourceLangButton.widthAnchor.constraint(equalTo: targetLangButton.widthAnchor),
        ])

        contentStack.addArrangedSubview(languageBar)
    }

    private func setupEngineHost() {
        let host = UIHostingController(rootView: EngineSelectorHostView(appState: appState))
        host.sizingOptions = .intrinsicContentSize
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        addChild(host)
        contentStack.addArrangedSubview(host.view)
        host.didMove(toParent: self)
        engineHost = host
    }

    private func setupMainCard() {
        mainCard.backgroundColor = TersoTheme.uiCardSurface
        mainCard.layer.cornerRadius = TersoTheme.mainCardRadius
        mainCard.layer.cornerCurve = .continuous
        mainCard.clipsToBounds = true

        let cardStack = UIStackView()
        cardStack.axis = .vertical
        cardStack.spacing = 0
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        mainCard.addSubview(cardStack)
        NSLayoutConstraint.activate([
            cardStack.topAnchor.constraint(equalTo: mainCard.topAnchor),
            cardStack.leadingAnchor.constraint(equalTo: mainCard.leadingAnchor),
            cardStack.trailingAnchor.constraint(equalTo: mainCard.trailingAnchor),
            cardStack.bottomAnchor.constraint(equalTo: mainCard.bottomAnchor),
        ])

        // -- Source Section (100% Native UIKit) --
        let sourceContainer = UIStackView()
        sourceContainer.axis = .vertical
        sourceContainer.spacing = 10
        sourceContainer.layoutMargins = UIEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        sourceContainer.isLayoutMarginsRelativeArrangement = true

        // Source header row
        sourceHeaderLabel.font = .preferredFont(forTextStyle: .footnote).withWeight(.semibold)
        sourceHeaderLabel.textColor = .secondaryLabel
        sourceHeaderLabel.setContentHuggingPriority(.required, for: .horizontal)

        keyboardPill.backgroundColor = TersoTheme.uiCobaltSoft
        keyboardPill.layer.cornerRadius = 11
        keyboardPill.layer.cornerCurve = .continuous
        keyboardPill.accessibilityIdentifier = "terso.keyboardBadge"

        keyboardIconView.image = UIImage(
            systemName: "keyboard",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        )
        keyboardIconView.tintColor = TersoTheme.uiCobalt
        keyboardIconView.contentMode = .scaleAspectFit

        keyboardPillLabel.font = .preferredFont(forTextStyle: .caption1).withWeight(.semibold)
        keyboardPillLabel.textColor = TersoTheme.uiCobalt

        let pillStack = UIStackView(arrangedSubviews: [keyboardIconView, keyboardPillLabel])
        pillStack.axis = .horizontal
        pillStack.alignment = .center
        pillStack.spacing = 4
        pillStack.translatesAutoresizingMaskIntoConstraints = false
        keyboardPill.addSubview(pillStack)
        NSLayoutConstraint.activate([
            pillStack.topAnchor.constraint(equalTo: keyboardPill.topAnchor, constant: 4),
            pillStack.bottomAnchor.constraint(equalTo: keyboardPill.bottomAnchor, constant: -4),
            pillStack.leadingAnchor.constraint(equalTo: keyboardPill.leadingAnchor, constant: 8),
            pillStack.trailingAnchor.constraint(equalTo: keyboardPill.trailingAnchor, constant: -8),
        ])

        var clearConfig = UIButton.Configuration.plain()
        clearConfig.image = UIImage(
            systemName: "xmark.circle.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)
        )
        clearConfig.baseForegroundColor = .tertiaryLabel
        clearConfig.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4)
        clearSourceButton.configuration = clearConfig
        clearSourceButton.accessibilityLabel = "清空"
        clearSourceButton.accessibilityIdentifier = "terso.clearSourceButton"
        clearSourceButton.addTarget(self, action: #selector(clearSourceTapped), for: .touchUpInside)

        let headerSpacer = UIView()
        let sourceHeaderRow = UIStackView(arrangedSubviews: [sourceHeaderLabel, keyboardPill, headerSpacer, clearSourceButton])
        sourceHeaderRow.axis = .horizontal
        sourceHeaderRow.alignment = .center
        sourceHeaderRow.spacing = 8
        sourceHeaderRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true

        // Native LocalizedTextView directly in UIKit hierarchy (zero UIViewRepresentable)
        sourceTextView.delegate = self
        sourceTextView.font = .systemFont(ofSize: 22, weight: .medium)
        sourceTextView.placeholderText = "输入文本"
        sourceTextView.accessibilityIdentifier = "terso.sourceTextInput"
        sourceTextView.onActiveKeyboardModeChange = { [weak self] primary in
            self?.appState.activeKeyboardPrimaryLanguage = primary
        }

        // Inline status row (OCR / Voice listening)
        statusInlineRow.axis = .horizontal
        statusInlineRow.alignment = .center
        statusInlineRow.spacing = 8
        statusInlineRow.isHidden = true

        statusSpinner.transform = CGAffineTransform(scaleX: 0.75, y: 0.75)
        statusDot.backgroundColor = TersoTheme.uiDanger
        statusDot.layer.cornerRadius = 4
        statusDot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            statusDot.widthAnchor.constraint(equalToConstant: 8),
            statusDot.heightAnchor.constraint(equalToConstant: 8),
        ])
        statusLabel.font = .preferredFont(forTextStyle: .footnote).withWeight(.medium)

        var stopListeningConfig = UIButton.Configuration.plain()
        stopListeningConfig.title = "停止"
        stopListeningConfig.baseForegroundColor = TersoTheme.uiDanger
        stopListeningConfig.contentInsets = .zero
        stopListeningButton.configuration = stopListeningConfig
        stopListeningButton.addTarget(self, action: #selector(stopListeningTapped), for: .touchUpInside)

        statusInlineRow.addArrangedSubview(statusSpinner)
        statusInlineRow.addArrangedSubview(statusDot)
        statusInlineRow.addArrangedSubview(statusLabel)
        statusInlineRow.addArrangedSubview(UIView())
        statusInlineRow.addArrangedSubview(stopListeningButton)

        // Empty bottom bar (粘贴 / 语音 / 取字)
        configurePillButton(
            pasteButton,
            title: "粘贴",
            systemImage: "doc.on.clipboard",
            foreground: TersoTheme.uiCobalt,
            background: TersoTheme.uiCobaltSoft
        )
        pasteButton.accessibilityIdentifier = "terso.pasteButton"
        pasteButton.addTarget(self, action: #selector(pasteTapped), for: .touchUpInside)

        configurePillButton(
            emptyMicButton,
            title: "语音",
            systemImage: "mic",
            foreground: .secondaryLabel,
            background: TersoTheme.uiNestedSurface
        )
        emptyMicButton.addTarget(self, action: #selector(micTapped), for: .touchUpInside)

        configurePillButton(
            emptyOCRButton,
            title: "取字",
            systemImage: "camera.viewfinder",
            foreground: .secondaryLabel,
            background: TersoTheme.uiNestedSurface
        )
        emptyOCRButton.showsMenuAsPrimaryAction = true
        emptyOCRButton.menu = makeOCRMenu()

        emptyActionsRow.axis = .horizontal
        emptyActionsRow.spacing = 8
        emptyActionsRow.alignment = .center
        emptyActionsRow.addArrangedSubview(pasteButton)
        emptyActionsRow.addArrangedSubview(emptyMicButton)
        emptyActionsRow.addArrangedSubview(emptyOCRButton)
        emptyActionsRow.addArrangedSubview(UIView())

        // Filled bottom bar (朗读 / 语音 / 取字 — zero character count noise)
        configureIconButton(sourceSpeakButton, systemImage: "speaker.wave.2", color: .secondaryLabel)
        sourceSpeakButton.accessibilityLabel = "朗读"
        sourceSpeakButton.addTarget(self, action: #selector(speakSourceTapped), for: .touchUpInside)

        configureIconButton(filledMicButton, systemImage: "mic", color: .secondaryLabel)
        filledMicButton.accessibilityLabel = "语音"
        filledMicButton.addTarget(self, action: #selector(micTapped), for: .touchUpInside)

        configureIconButton(filledOCRButton, systemImage: "camera.viewfinder", color: .secondaryLabel)
        filledOCRButton.accessibilityLabel = "取字"
        filledOCRButton.showsMenuAsPrimaryAction = true
        filledOCRButton.menu = makeOCRMenu()

        filledActionsRow.axis = .horizontal
        filledActionsRow.spacing = 8
        filledActionsRow.alignment = .center
        filledActionsRow.addArrangedSubview(sourceSpeakButton)
        filledActionsRow.addArrangedSubview(UIView())
        filledActionsRow.addArrangedSubview(filledMicButton)
        filledActionsRow.addArrangedSubview(filledOCRButton)

        sourceContainer.addArrangedSubview(sourceHeaderRow)
        sourceContainer.addArrangedSubview(sourceTextView)
        sourceContainer.addArrangedSubview(statusInlineRow)
        sourceContainer.addArrangedSubview(emptyActionsRow)
        sourceContainer.addArrangedSubview(filledActionsRow)

        // Hairline separator
        let separatorWrapper = UIView()
        let separator = UIView()
        separator.backgroundColor = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        separatorWrapper.addSubview(separator)
        NSLayoutConstraint.activate([
            separator.topAnchor.constraint(equalTo: separatorWrapper.topAnchor),
            separator.bottomAnchor.constraint(equalTo: separatorWrapper.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: separatorWrapper.leadingAnchor, constant: 16),
            separator.trailingAnchor.constraint(equalTo: separatorWrapper.trailingAnchor, constant: -16),
            separator.heightAnchor.constraint(equalToConstant: 1.0 / UIScreen.main.scale),
        ])

        // -- Target Section (Embedded SwiftUI Panel) --
        let output = UIHostingController(rootView: TranslateOutputPanelView(appState: appState))
        output.sizingOptions = .intrinsicContentSize
        output.safeAreaRegions = []
        output.view.backgroundColor = .clear
        addChild(output)

        cardStack.addArrangedSubview(sourceContainer)
        cardStack.addArrangedSubview(separatorWrapper)
        cardStack.addArrangedSubview(output.view)
        output.didMove(toParent: self)
        outputHost = output

        contentStack.addArrangedSubview(mainCard)
    }

    private func setupExtrasHost() {
        let host = UIHostingController(rootView: TranslateExtrasHostView(appState: appState))
        host.sizingOptions = .intrinsicContentSize
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        addChild(host)
        contentStack.addArrangedSubview(host.view)
        host.didMove(toParent: self)
        extrasHost = host
    }

    private func setupToast() {
        toastContainer.backgroundColor = UIColor.black.withAlphaComponent(0.84)
        toastContainer.layer.cornerRadius = 18
        toastContainer.layer.cornerCurve = .continuous
        toastContainer.alpha = 0
        toastContainer.isUserInteractionEnabled = false
        toastContainer.translatesAutoresizingMaskIntoConstraints = false

        toastLabel.font = .preferredFont(forTextStyle: .footnote).withWeight(.semibold)
        toastLabel.textColor = .white
        toastLabel.translatesAutoresizingMaskIntoConstraints = false
        toastContainer.addSubview(toastLabel)

        view.addSubview(toastContainer)
        NSLayoutConstraint.activate([
            toastLabel.topAnchor.constraint(equalTo: toastContainer.topAnchor, constant: 8),
            toastLabel.bottomAnchor.constraint(equalTo: toastContainer.bottomAnchor, constant: -8),
            toastLabel.leadingAnchor.constraint(equalTo: toastContainer.leadingAnchor, constant: 16),
            toastLabel.trailingAnchor.constraint(equalTo: toastContainer.trailingAnchor, constant: -16),

            toastContainer.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toastContainer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14),
        ])
    }

    // MARK: - Observation & UI Sync

    private func bindState() {
        observer.start { [weak self] in
            self?.syncUI()
        }
    }

    private func syncUI() {
        // Language buttons & menus
        updateLanguageButton(
            sourceLangButton,
            title: appState.sourceHeaderTitle,
            color: .label,
            chevronColor: .secondaryLabel
        )
        sourceLangButton.accessibilityLabel = "源语言：\(appState.sourceHeaderTitle)"
        sourceLangButton.menu = makeSourceLanguageMenu()

        updateLanguageButton(
            targetLangButton,
            title: appState.targetLanguage.displayName,
            color: TersoTheme.uiCobalt,
            chevronColor: TersoTheme.uiCobalt.withAlphaComponent(0.8)
        )
        targetLangButton.accessibilityLabel = "目标语言：\(appState.targetLanguage.displayName)"
        targetLangButton.menu = makeTargetLanguageMenu()

        swapButton.accessibilityValue = "当前为\(appState.sourceHeaderTitle)翻译为\(appState.targetLanguage.displayName)"

        // Source header: pure language label; transient keyboard icon only during language switch
        sourceHeaderLabel.text = appState.sourceHeaderTitle
        if let transient = appState.keyboardToastText, appState.autoSwitchKeyboard {
            keyboardPill.isHidden = false
            keyboardPill.accessibilityLabel = transient
            keyboardPillLabel.text = transient
            keyboardPillLabel.isHidden = false
        } else {
            keyboardPill.isHidden = true
        }

        // Source text & keyboard locale
        let desiredFontSize: CGFloat = appState.sourceText.count > 120 ? 20 : 22
        if sourceTextView.font?.pointSize != desiredFontSize {
            sourceTextView.font = .systemFont(ofSize: desiredFontSize, weight: .medium)
        }
        if !isSyncingTextFromState, sourceTextView.text != appState.sourceText {
            isSyncingTextFromState = true
            sourceTextView.text = appState.sourceText
            isSyncingTextFromState = false
        }
        sourceTextView.autoSwitchKeyboardEnabled = appState.autoSwitchKeyboard
        sourceTextView.locale = appState.effectiveKeyboardLocale

        let hasText = !appState.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        clearSourceButton.isHidden = appState.sourceText.isEmpty
        emptyActionsRow.isHidden = hasText
        filledActionsRow.isHidden = !hasText

        let speakingSource = appState.speechSynthesizer.speakingIdentifier == "canvas.source"
        configureIconButton(
            sourceSpeakButton,
            systemImage: speakingSource ? "waveform" : "speaker.wave.2",
            color: speakingSource ? TersoTheme.uiCobalt : .secondaryLabel
        )
        sourceSpeakButton.accessibilityLabel = speakingSource ? "停止" : "朗读"

        let recordingCanvas = appState.speechRecognizer.isRecording && appState.speechRecognizer.activeTag == "canvas"
        configureIconButton(
            filledMicButton,
            systemImage: recordingCanvas ? "stop.circle.fill" : "mic",
            color: recordingCanvas ? TersoTheme.uiDanger : .secondaryLabel
        )

        if appState.isOCRRecognizing {
            statusInlineRow.isHidden = false
            statusSpinner.isHidden = false
            statusSpinner.startAnimating()
            statusDot.isHidden = true
            statusLabel.text = "识别中…"
            statusLabel.textColor = .secondaryLabel
            stopListeningButton.isHidden = true
        } else if recordingCanvas {
            statusInlineRow.isHidden = false
            statusSpinner.isHidden = true
            statusSpinner.stopAnimating()
            statusDot.isHidden = false
            statusLabel.text = "聆听中…"
            statusLabel.textColor = TersoTheme.uiDanger
            stopListeningButton.isHidden = false
        } else {
            statusInlineRow.isHidden = true
            statusSpinner.stopAnimating()
        }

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

        // Toast
        if let toast = appState.toastMessage {
            toastLabel.text = toast
            UIView.animate(withDuration: 0.2) {
                self.toastContainer.alpha = 1
            }
        } else if toastContainer.alpha > 0 {
            UIView.animate(withDuration: 0.2) {
                self.toastContainer.alpha = 0
            }
        }
    }

    // MARK: - Helpers & Menus

    private func updateLanguageButton(
        _ button: UIButton,
        title: String,
        color: UIColor,
        chevronColor: UIColor
    ) {
        var config = UIButton.Configuration.plain()
        var attributed = AttributedString(title)
        attributed.font = .preferredFont(forTextStyle: .subheadline).withWeight(.semibold)
        attributed.foregroundColor = color
        config.attributedTitle = attributed
        config.image = UIImage(
            systemName: "chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        )?.withTintColor(chevronColor, renderingMode: .alwaysOriginal)
        config.imagePlacement = .trailing
        config.imagePadding = 5
        config.titleLineBreakMode = .byTruncatingTail
        config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 6, bottom: 10, trailing: 6)
        button.configuration = config
    }

    private func configurePillButton(
        _ button: UIButton,
        title: String,
        systemImage: String,
        foreground: UIColor,
        background: UIColor
    ) {
        var config = UIButton.Configuration.filled()
        var attributed = AttributedString(title)
        attributed.font = .preferredFont(forTextStyle: .footnote).withWeight(.medium)
        config.attributedTitle = attributed
        config.image = UIImage(
            systemName: systemImage,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        )
        config.imagePadding = 5
        config.baseForegroundColor = foreground
        config.baseBackgroundColor = background
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 12)
        button.configuration = config
    }

    private func configureIconButton(_ button: UIButton, systemImage: String, color: UIColor) {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(
            systemName: systemImage,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        )
        config.baseForegroundColor = color
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
        button.configuration = config
    }

    private func makeSourceLanguageMenu() -> UIMenu {
        let quick = TranslationLanguage.sourceLanguages.prefix(8).map { lang in
            UIAction(
                title: lang.displayName,
                state: lang == appState.sourceLanguage ? .on : .off
            ) { [weak self] _ in
                self?.appState.selectSourceLanguage(lang)
            }
        }
        let more = UIAction(title: "更多语言…") { [weak self] _ in
            self?.presentLanguagePicker(isSource: true)
        }
        return UIMenu(children: [
            UIMenu(options: .displayInline, children: quick),
            more,
        ])
    }

    private func makeTargetLanguageMenu() -> UIMenu {
        let quick = TranslationLanguage.concreteLanguages.prefix(8).map { lang in
            UIAction(
                title: lang.displayName,
                state: lang == appState.targetLanguage ? .on : .off
            ) { [weak self] _ in
                self?.appState.selectTargetLanguage(lang)
            }
        }
        let more = UIAction(title: "更多语言…") { [weak self] _ in
            self?.presentLanguagePicker(isSource: false)
        }
        return UIMenu(children: [
            UIMenu(options: .displayInline, children: quick),
            more,
        ])
    }

    private func makeOCRMenu() -> UIMenu {
        let camera = UIAction(title: "拍照", image: UIImage(systemName: "camera")) { [weak self] _ in
            self?.presentCameraOrPhotos(preferCamera: true)
        }
        let album = UIAction(title: "相册", image: UIImage(systemName: "photo.on.rectangle")) { [weak self] _ in
            self?.presentCameraOrPhotos(preferCamera: false)
        }
        return UIMenu(children: [camera, album])
    }

    private func presentLanguagePicker(isSource: Bool) {
        let picker = LanguagePickerViewController(
            title: isSource ? "源语言" : "目标语言",
            languages: isSource ? TranslationLanguage.sourceLanguages : TranslationLanguage.concreteLanguages,
            selected: isSource ? appState.sourceLanguage : appState.targetLanguage
        ) { [weak self] selected in
            if isSource {
                self?.appState.selectSourceLanguage(selected)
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

    @objc private func swapLanguagesTapped() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if !UIAccessibility.isReduceMotionEnabled {
            swapAngle += .pi
            UIView.animate(springDuration: 0.34, bounce: 0.28) {
                self.swapButton.transform = CGAffineTransform(rotationAngle: self.swapAngle)
            }
        }
        appState.swapLanguages()
    }

    @objc private func clearSourceTapped() {
        appState.clearSource()
    }

    @objc private func pasteTapped() {
        appState.pasteFromClipboard()
    }

    @objc private func micTapped() {
        let loc = appState.effectiveSourceLanguage.locale ?? Locale(identifier: "zh-Hans")
        appState.speechRecognizer.toggleRecording(locale: loc, tag: "canvas") { [weak self] transcript in
            self?.appState.handleSourceTextChanged(transcript)
        }
    }

    @objc private func stopListeningTapped() {
        appState.speechRecognizer.stopRecording()
    }

    @objc private func speakSourceTapped() {
        appState.speechSynthesizer.toggleSpeak(
            appState.sourceText,
            language: appState.effectiveSourceLanguage,
            identifier: "canvas.source"
        )
    }
}

// MARK: - UITextViewDelegate

extension TranslateViewController: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) {
        let newText = textView.text ?? ""
        isSyncingTextFromState = true
        appState.handleSourceTextChanged(newText)
        isSyncingTextFromState = false
        if let localized = textView as? LocalizedTextView {
            localized.updatePlaceholderVisibility()
            localized.updateScrollAndHeight()
        }
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        appState.isSourceFocused = true
        let doneItem = UIBarButtonItem(title: "完成", style: .done, target: self, action: #selector(dismissKeyboardTapped))
        let settingsItem = UIBarButtonItem(
            image: UIImage(systemName: "gearshape"),
            style: .plain,
            target: self,
            action: #selector(openSettingsTapped)
        )
        settingsItem.accessibilityLabel = "设置"
        settingsItem.accessibilityIdentifier = "terso.settingsButton"
        navigationItem.rightBarButtonItems = [doneItem, settingsItem]
        if let localized = textView as? LocalizedTextView {
            appState.activeKeyboardPrimaryLanguage = localized.textInputMode?.primaryLanguage
        }
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        appState.isSourceFocused = false
        let settingsItem = UIBarButtonItem(
            image: UIImage(systemName: "gearshape"),
            style: .plain,
            target: self,
            action: #selector(openSettingsTapped)
        )
        settingsItem.accessibilityLabel = "设置"
        settingsItem.accessibilityIdentifier = "terso.settingsButton"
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

// MARK: - Embedded SwiftUI Components for Translate Screen

private struct EngineSelectorHostView: View {
    @Bindable var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                ForEach(TranslationEngine.allCases) { engine in
                    let isSelected = appState.selectedEngine == engine
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                            appState.selectEngine(engine)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(appState.engineDotColor(for: engine))
                                .frame(width: 6, height: 6)
                            Text(engine.displayName)
                                .font(.footnote.weight(isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? .primary : .secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(TersoTheme.cardSurface)
                                    .shadow(color: .black.opacity(0.06), radius: 3, y: 1)
                            }
                        }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("terso.engine.\(engine.rawValue)")
                }
            }
            .padding(3)
            .frame(height: 38)
            .background(Capsule().fill(Color(.quaternarySystemFill)))

            #if DEBUG
            if appState.isUsingDebugFixtureOutput {
                HStack(spacing: 4) {
                    Image(systemName: "wrench.and.screwdriver")
                        .font(.caption2)
                    Text("模拟器演示")
                        .font(.caption2.weight(.medium))
                }
                .foregroundStyle(TersoTheme.warning)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(TersoTheme.warning.opacity(0.12)))
            }
            #endif
        }
    }
}

private struct TranslateOutputPanelView: View {
    @Bindable var appState: AppState
    @State private var showCopiedCheck = false

    private var targetFontSize: CGFloat {
        appState.translatedText.count > 120 ? 20 : 22
    }

    private var debugFixtureActive: Bool {
        #if DEBUG
        return appState.debugFixtureEnabled
        #else
        return false
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(appState.targetLanguage.displayName)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(TersoTheme.cobalt)

                Spacer()

                if appState.isTranslating {
                    Button("停止") {
                        appState.cancelActiveTranslation(silent: true)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(TersoTheme.nestedSurface))
                } else if !appState.translatedText.isEmpty {
                    let isSpeaking = appState.speechSynthesizer.speakingIdentifier == "canvas.target"
                    Button {
                        appState.speechSynthesizer.toggleSpeak(
                            appState.translatedText,
                            language: appState.targetLanguage,
                            identifier: "canvas.target"
                        )
                    } label: {
                        Image(systemName: isSpeaking ? "waveform" : "speaker.wave.2.fill")
                            .font(.subheadline)
                            .foregroundStyle(TersoTheme.cobalt)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(TersoTheme.cobaltSoft))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isSpeaking ? "停止" : "朗读")
                }
            }

            outputBody

            if !appState.translatedText.isEmpty && !appState.isTranslating {
                actionToolbar
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(minHeight: 136, alignment: .topLeading)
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
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("翻译中…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 8)
        } else if !appState.translatedText.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(appState.translatedText)
                    .font(.system(size: targetFontSize, weight: .semibold))
                    .foregroundStyle(TersoTheme.cobalt)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let pron = appState.pronunciation, !pron.isEmpty {
                    Text(pron)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        } else {
            Spacer(minLength: 20)
        }
    }

    private var unconfiguredView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "key.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(TersoTheme.warning)
                Text("未配置模型")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
            }
            HStack(spacing: 8) {
                Button {
                    appState.openModelConfigurationFromCanvas()
                } label: {
                    Text("配置")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(TersoTheme.cobalt))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("terso.goConfigureModelButton")

                Button {
                    appState.selectEngine(.systemTranslation)
                } label: {
                    Text("系统翻译")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(TersoTheme.nestedSurface))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
    }

    private func appleUnavailableView(_ status: AppleIntelligenceAvailability) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(TersoTheme.warning)
                Text(status.unavailableTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
            }
            HStack(spacing: 8) {
                if status == .notEnabled {
                    Button {
                        appState.openSystemSettings()
                    } label: {
                        Text("系统设置")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(TersoTheme.cobalt))
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    appState.selectEngine(.systemTranslation)
                } label: {
                    Text("系统翻译")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(status == .notEnabled ? Color.primary : Color.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(status == .notEnabled ? TersoTheme.nestedSurface : TersoTheme.cobalt))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func failureView(_ failure: TranslationFailure) -> some View {
        if case .unconfiguredCustomModel = failure {
            unconfiguredView
        } else if case .appleIntelligenceUnavailable(let status) = failure {
            appleUnavailableView(status)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(TersoTheme.danger)
                    Text(failure.errorDescription ?? "翻译失败")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                }
                HStack(spacing: 8) {
                    Button {
                        appState.triggerTranslation(immediate: true)
                    } label: {
                        Text("重试")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(Capsule().fill(TersoTheme.cobalt))
                    }
                    .buttonStyle(.plain)

                    if appState.selectedEngine == .customModel {
                        Button {
                            appState.shouldOpenAddModelInSettings = false
                            appState.isSettingsPresented = true
                        } label: {
                            Text("配置")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(Capsule().fill(TersoTheme.nestedSurface))
                        }
                        .buttonStyle(.plain)
                    }

                    if appState.selectedEngine != .systemTranslation {
                        Button {
                            appState.selectEngine(.systemTranslation)
                        } label: {
                            Text("系统翻译")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(Capsule().fill(TersoTheme.nestedSurface))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var actionToolbar: some View {
        HStack(spacing: 14) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                appState.copyTranslation()
                showCopiedCheck = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    showCopiedCheck = false
                }
            } label: {
                Image(systemName: showCopiedCheck ? "checkmark" : "doc.on.doc")
                    .font(.subheadline)
                    .foregroundStyle(showCopiedCheck ? TersoTheme.engineSystem : .secondary)
                    .frame(width: 34, height: 34)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("复制")

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                appState.toggleFavoriteCurrent()
            } label: {
                Image(systemName: appState.isCurrentFavorite ? "star.fill" : "star")
                    .font(.subheadline)
                    .foregroundStyle(appState.isCurrentFavorite ? TersoTheme.favoriteGold : .secondary)
                    .frame(width: 34, height: 34)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(appState.isCurrentFavorite ? "已收藏" : "收藏")
            .accessibilityIdentifier("terso.favoriteButton")

            Button {
                appState.isFullScreenPresented = true
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 34)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("全屏")
            .accessibilityIdentifier("terso.fullScreenButton")

            Spacer()

            if appState.includeUsageNote, let note = appState.usageNote, !note.isEmpty {
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        appState.isUsageNoteExpanded.toggle()
                    }
                } label: {
                    Image(systemName: appState.isUsageNoteExpanded ? "sparkles.rectangle.stack.fill" : "sparkles")
                        .font(.subheadline)
                        .foregroundStyle(appState.isUsageNoteExpanded ? TersoTheme.cobalt : .secondary)
                        .frame(width: 34, height: 34)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("表达说明")
            }

            Button {
                appState.triggerTranslation(immediate: true)
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 34)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("重译")
        }
        .padding(.top, 2)
    }
}

private struct TranslateExtrasHostView: View {
    @Bindable var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shouldShow: Bool {
        guard !appState.translatedText.isEmpty else { return false }
        if appState.selectedEngine == .customModel { return true }
        #if DEBUG
        if appState.isUsingDebugFixtureOutput { return true }
        #endif
        return false
    }

    var body: some View {
        if shouldShow {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    ForEach(TranslationTone.allCases) { tone in
                        let active = appState.selectedTone == tone
                        Button {
                            UISelectionFeedbackGenerator().selectionChanged()
                            appState.selectTone(tone)
                        } label: {
                            Text(tone.displayName)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(active ? .white : .secondary)
                                .padding(.horizontal, 16)
                                .frame(height: 32)
                                .background(Capsule().fill(active ? TersoTheme.cobalt : TersoTheme.cardSurface))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                    Spacer()
                }

                if appState.includeUsageNote,
                   appState.isUsageNoteExpanded,
                   let note = appState.usageNote,
                   !note.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(TersoTheme.cobalt)
                            Text("表达说明")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                                    appState.isUsageNoteExpanded = false
                                }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.plain)
                        }
                        Text(note)
                            .font(.footnote)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: TersoTheme.nestedCardRadius, style: .continuous)
                            .fill(TersoTheme.cardSurface)
                    )
                }
            }
        }
    }
}
