import UIKit

final class ConversationViewController: UIViewController {
    private let appState: AppState
    private let observer = StateObserver()

    private let fallbackLabel = UILabel()

    private var flipBarButton: UIBarButtonItem!
    private var autoSpeakBarButton: UIBarButtonItem!
    private var clearBarButton: UIBarButtonItem!

    private let topPane = SpeakerPane(side: .top)
    private let bottomPane = SpeakerPane(side: .bottom)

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
        title = "对话"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = .systemGroupedBackground

        setupNavigationItems()
        setupLayout()
        wirePaneActions()
        bindState()
    }

    private func setupNavigationItems() {
        flipBarButton = UIBarButtonItem(
            image: UIImage(systemName: "arrow.up.and.down.text.horizontal"),
            style: .plain,
            target: self,
            action: #selector(flipTapped)
        )
        flipBarButton.accessibilityIdentifier = "terso.flipTopButton"

        autoSpeakBarButton = UIBarButtonItem(
            image: UIImage(systemName: "speaker.wave.2.fill"),
            style: .plain,
            target: self,
            action: #selector(autoSpeakTapped)
        )
        autoSpeakBarButton.accessibilityLabel = "自动朗读"

        clearBarButton = UIBarButtonItem(
            image: UIImage(systemName: "trash"),
            style: .plain,
            target: self,
            action: #selector(clearTapped)
        )
        clearBarButton.accessibilityLabel = "清空"
    }

    private func setupLayout() {
        fallbackLabel.font = .preferredFont(forTextStyle: .footnote)
        fallbackLabel.adjustsFontForContentSizeCategory = true
        fallbackLabel.numberOfLines = 0
        fallbackLabel.textColor = .secondaryLabel
        fallbackLabel.isHidden = true

        let cardsStack = UIStackView(arrangedSubviews: [topPane, bottomPane])
        cardsStack.axis = .vertical
        cardsStack.spacing = 12
        cardsStack.distribution = .fillEqually

        let outerStack = UIStackView(arrangedSubviews: [fallbackLabel, cardsStack])
        outerStack.axis = .vertical
        outerStack.spacing = 8
        outerStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(outerStack)

        NSLayoutConstraint.activate([
            outerStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            outerStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            outerStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            outerStack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
        ])
    }

    private func wirePaneActions() {
        topPane.micButton.addTarget(self, action: #selector(topMicTapped), for: .touchUpInside)
        bottomPane.micButton.addTarget(self, action: #selector(bottomMicTapped), for: .touchUpInside)

        topPane.keyboardButton.accessibilityIdentifier = "terso.convTopKeyboard"
        bottomPane.keyboardButton.accessibilityIdentifier = "terso.convBottomKeyboard"
        topPane.keyboardButton.addTarget(self, action: #selector(topKeyboardTapped), for: .touchUpInside)
        bottomPane.keyboardButton.addTarget(self, action: #selector(bottomKeyboardTapped), for: .touchUpInside)

        topPane.speakButton.addTarget(self, action: #selector(topSpeakTapped), for: .touchUpInside)
        bottomPane.speakButton.addTarget(self, action: #selector(bottomSpeakTapped), for: .touchUpInside)
    }

    private func bindState() {
        observer.start { [weak self] in
            self?.syncUI()
        }
    }

    private func syncUI() {
        if let banner = appState.conversationFallbackBanner, !banner.isEmpty {
            fallbackLabel.text = banner
            fallbackLabel.isHidden = false
        } else {
            fallbackLabel.isHidden = true
        }

        flipBarButton.isSelected = appState.isTopFlipped
        flipBarButton.accessibilityLabel = appState.isTopFlipped ? "恢复方向" : "翻转"

        autoSpeakBarButton.image = UIImage(systemName: appState.autoSpeakConversation ? "speaker.wave.2.fill" : "speaker.slash")
        autoSpeakBarButton.isSelected = appState.autoSpeakConversation

        if appState.conversationTurns.isEmpty {
            navigationItem.rightBarButtonItems = [autoSpeakBarButton, flipBarButton]
        } else {
            navigationItem.rightBarButtonItems = [clearBarButton, autoSpeakBarButton, flipBarButton]
        }

        let targetTransform: CGAffineTransform = appState.isTopFlipped
            ? CGAffineTransform(rotationAngle: .pi)
            : .identity
        if topPane.transform != targetTransform {
            if UIAccessibility.isReduceMotionEnabled {
                UIView.transition(with: topPane, duration: 0.2, options: .transitionCrossDissolve) {
                    self.topPane.transform = targetTransform
                }
            } else {
                UIView.animate(springDuration: 0.42, bounce: 0.16) {
                    self.topPane.transform = targetTransform
                }
            }
        }

        let latestTurn = appState.conversationTurns.last
        let topRecording = appState.speechRecognizer.isRecording && appState.speechRecognizer.activeTag == "conv.top"
        let bottomRecording = appState.speechRecognizer.isRecording && appState.speechRecognizer.activeTag == "conv.bottom"

        topPane.update(
            turn: latestTurn,
            menu: makeLanguageMenu(selected: appState.topLanguage) { [weak self] in self?.appState.topLanguage = $0 },
            isRecording: topRecording,
            isSpeaking: appState.speechSynthesizer.speakingIdentifier == "conv.top"
        )
        bottomPane.update(
            turn: latestTurn,
            menu: makeLanguageMenu(selected: appState.bottomLanguage) { [weak self] in self?.appState.bottomLanguage = $0 },
            isRecording: bottomRecording,
            isSpeaking: appState.speechSynthesizer.speakingIdentifier == "conv.bottom"
        )
    }

    private func makeLanguageMenu(
        selected: TranslationLanguage,
        onSelect: @escaping (TranslationLanguage) -> Void
    ) -> UIMenu {
        let actions = TranslationLanguage.concreteLanguages.map { lang in
            UIAction(title: lang.displayName, state: lang == selected ? .on : .off) { _ in
                onSelect(lang)
            }
        }
        return UIMenu(children: actions)
    }

    // MARK: - Actions

    @objc private func flipTapped() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        appState.isTopFlipped.toggle()
    }

    @objc private func autoSpeakTapped() {
        appState.autoSpeakConversation.toggle()
    }

    @objc private func clearTapped() {
        let alert = UIAlertController(title: "清空对话？", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "清空", style: .destructive) { [weak self] _ in
            self?.appState.clearConversation()
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    @objc private func topMicTapped() { toggleMic(side: .top) }
    @objc private func bottomMicTapped() { toggleMic(side: .bottom) }

    private func toggleMic(side: ConversationTurn.SpeakerSide) {
        let language = side == .top ? appState.topLanguage : appState.bottomLanguage
        let tag = side == .top ? "conv.top" : "conv.bottom"
        let loc = language.locale ?? Locale(identifier: "zh-Hans")
        appState.speechRecognizer.toggleRecording(locale: loc, tag: tag) { [weak self] transcript in
            if !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self?.appState.submitConversationText(transcript, from: side)
            }
        }
    }

    @objc private func topKeyboardTapped() { presentInputSheet(side: .top) }
    @objc private func bottomKeyboardTapped() { presentInputSheet(side: .bottom) }

    private func presentInputSheet(side: ConversationTurn.SpeakerSide) {
        let language = side == .top ? appState.topLanguage : appState.bottomLanguage
        let sheetVC = ConversationTextInputViewController(
            language: language,
            autoSwitchKeyboard: appState.autoSwitchKeyboard
        ) { [weak self] text in
            self?.appState.submitConversationText(text, from: side)
        }
        let nav = UINavigationController(rootViewController: sheetVC)
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium()]
            sheet.prefersGrabberVisible = true
        }
        present(nav, animated: true)
    }

    @objc private func topSpeakTapped() { speak(side: .top) }
    @objc private func bottomSpeakTapped() { speak(side: .bottom) }

    private func speak(side: ConversationTurn.SpeakerSide) {
        guard let turn = appState.conversationTurns.last else { return }
        let text = turn.side == side ? turn.sourceText : turn.translatedText
        guard !text.isEmpty else { return }
        let language = side == .top ? appState.topLanguage : appState.bottomLanguage
        appState.speechSynthesizer.toggleSpeak(text, language: language, identifier: "conv.\(side)")
    }
}

// MARK: - Speaker pane

private final class SpeakerPane: UIView {
    private let side: ConversationTurn.SpeakerSide
    private let transcript = UITextView()
    private let languageButton = UIButton(configuration: .plain())
    let speakButton = UIButton(configuration: .plain())
    let micButton = UIButton(configuration: .plain())
    let keyboardButton = UIButton(configuration: .plain())
    private var turn: ConversationTurn?
    private var isRecording = false

    init(side: ConversationTurn.SpeakerSide) {
        self.side = side
        super.init(frame: .zero)

        backgroundColor = .secondarySystemGroupedBackground
        layer.cornerRadius = 24
        layer.cornerCurve = .continuous
        clipsToBounds = true

        var langConfig = UIButton.Configuration.plain()
        langConfig.titleLineBreakMode = .byTruncatingTail
        langConfig.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 2, bottom: 6, trailing: 6)
        langConfig.baseForegroundColor = side == .top ? .label : TersoTheme.uiAccent
        languageButton.configuration = langConfig
        languageButton.showsMenuAsPrimaryAction = true
        languageButton.changesSelectionAsPrimaryAction = true
        languageButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        keyboardButton.configuration?.image = UIImage(systemName: "keyboard")
        keyboardButton.accessibilityLabel = "输入"
        micButton.configuration?.preferredSymbolConfigurationForImage = .init(textStyle: .title2)
        for button in [speakButton, keyboardButton, micButton] {
            let hitWidth = button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44)
            hitWidth.priority = .defaultHigh
            hitWidth.isActive = true
        }

        transcript.backgroundColor = .clear
        transcript.isEditable = false
        transcript.isSelectable = true
        transcript.scrollsToTop = false
        transcript.textContainerInset = UIEdgeInsets(top: 4, left: 0, bottom: 8, right: 0)
        transcript.textContainer.lineFragmentPadding = 0
        transcript.translatesAutoresizingMaskIntoConstraints = false
        addSubview(transcript)

        let divider = UIView()
        divider.backgroundColor = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        addSubview(divider)

        let controls = UIStackView(arrangedSubviews: [languageButton, UIView(), speakButton, keyboardButton, micButton])
        controls.alignment = .center
        controls.translatesAutoresizingMaskIntoConstraints = false
        addSubview(controls)

        NSLayoutConstraint.activate([
            transcript.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            transcript.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            transcript.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            transcript.bottomAnchor.constraint(equalTo: divider.topAnchor, constant: -8),

            divider.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            divider.heightAnchor.constraint(equalToConstant: 0.5),
            divider.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -6),

            controls.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            controls.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            controls.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            controls.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (pane: SpeakerPane, _) in
            pane.renderTranscript()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(turn: ConversationTurn?, menu: UIMenu, isRecording: Bool, isSpeaking: Bool) {
        languageButton.menu = menu
        let text = turn.map { $0.side == side ? $0.sourceText : $0.translatedText } ?? ""
        speakButton.isHidden = text.isEmpty
        speakButton.configuration?.image = UIImage(systemName: isSpeaking ? "waveform" : "speaker.wave.2")
        speakButton.accessibilityLabel = isSpeaking ? "停止朗读" : "朗读"
        micButton.configuration?.image = UIImage(systemName: isRecording ? "stop.fill" : "mic.fill")
        micButton.tintColor = isRecording ? .systemRed : nil
        micButton.accessibilityLabel = isRecording ? "停止" : "说话"

        guard self.turn != turn || self.isRecording != isRecording else { return }
        let newTurn = self.turn?.id != turn?.id
        self.turn = turn
        self.isRecording = isRecording
        if newTurn && !UIAccessibility.isReduceMotionEnabled {
            UIView.transition(with: transcript, duration: 0.22, options: .transitionCrossDissolve) {
                self.renderTranscript()
            }
        } else {
            renderTranscript()
        }
        if newTurn { transcript.setContentOffset(.zero, animated: false) }
    }

    private func renderTranscript() {
        let content = NSMutableAttributedString(string: "")
        if isRecording {
            content.append(NSAttributedString(string: "聆听中…", attributes: [
                .font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: UIColor.systemRed,
            ]))
        } else if let turn {
            let translation = turn.isStreaming && turn.translatedText.isEmpty ? "翻译中…" : turn.translatedText
            let secondary = turn.side == side ? translation : turn.sourceText
            let primary = turn.side == side ? turn.sourceText : translation
            if !secondary.isEmpty {
                content.append(NSAttributedString(string: secondary + "\n", attributes: [
                    .font: UIFont.preferredFont(forTextStyle: .footnote), .foregroundColor: UIColor.secondaryLabel,
                ]))
            }
            content.append(NSAttributedString(string: primary, attributes: [
                .font: UIFont.preferredFont(forTextStyle: .title2), .foregroundColor: UIColor.label,
            ]))
        }
        transcript.attributedText = content
    }
}

// MARK: - Native UIKit Conversation Text Input Sheet (Direct LocalizedTextView)

private final class ConversationTextInputViewController: UIViewController, UITextViewDelegate {
    private let language: TranslationLanguage
    private let autoSwitchKeyboard: Bool
    private let onSubmit: (String) -> Void

    private let textView = LocalizedTextView()
    private var submitItem: UIBarButtonItem!

    init(
        language: TranslationLanguage,
        autoSwitchKeyboard: Bool,
        onSubmit: @escaping (String) -> Void
    ) {
        self.language = language
        self.autoSwitchKeyboard = autoSwitchKeyboard
        self.onSubmit = onSubmit
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = language.displayName
        view.backgroundColor = .systemBackground

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "取消",
            style: .plain,
            target: self,
            action: #selector(cancelTapped)
        )
        submitItem = UIBarButtonItem(
            title: "翻译",
            style: .prominent,
            target: self,
            action: #selector(submitTapped)
        )
        submitItem.isEnabled = false
        navigationItem.rightBarButtonItem = submitItem

        textView.delegate = self
        textView.font = .preferredFont(forTextStyle: .body)
        textView.tintColor = nil
        textView.placeholderText = "输入文本"
        textView.locale = language.locale
        textView.autoSwitchKeyboardEnabled = autoSwitchKeyboard
        textView.accessibilityIdentifier = "terso.conversationTextInput"
        textView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(textView)
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            textView.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if textView.bounds.height > 0, textView.maxHeight != textView.bounds.height {
            textView.maxHeight = textView.bounds.height
            textView.updateScrollAndHeight()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        textView.becomeFirstResponder()
    }

    func textViewDidChange(_ textView: UITextView) {
        let trimmed = (textView.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        submitItem.isEnabled = !trimmed.isEmpty
        if let localized = textView as? LocalizedTextView {
            localized.updatePlaceholderVisibility()
            localized.updateScrollAndHeight()
        }
    }

    @objc private func cancelTapped() {
        dismiss(animated: true)
    }

    @objc private func submitTapped() {
        let value = textView.text ?? ""
        dismiss(animated: true) { [onSubmit] in
            onSubmit(value)
        }
    }
}
