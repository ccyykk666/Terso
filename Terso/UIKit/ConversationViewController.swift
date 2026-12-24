import UIKit

/// Face-to-face bilingual conversation screen with two independent rounded cards
/// supporting direct inline localized typing (no modal sheet) and voice input.
final class ConversationViewController: UIViewController {
    private let appState: AppState
    private let observer = StateObserver()

    private let fallbackLabel = UILabel()

    private var flipBarButton: UIBarButtonItem!
    private var autoSpeakBarButton: UIBarButtonItem!
    private var clearBarButton: UIBarButtonItem!
    private var doneBarButton: UIBarButtonItem!

    private let topContainer = UIView()
    private let topPane = SpeakerPane(side: .top)
    private let bottomPane = SpeakerPane(side: .bottom)
    private var hasAppliedInitialTransform = false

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

        doneBarButton = UIBarButtonItem(
            title: "完成",
            style: .prominent,
            target: self,
            action: #selector(dismissKeyboardTapped)
        )
    }

    private func setupLayout() {
        fallbackLabel.font = .preferredFont(forTextStyle: .footnote)
        fallbackLabel.adjustsFontForContentSizeCategory = true
        fallbackLabel.numberOfLines = 0
        fallbackLabel.textColor = .secondaryLabel
        fallbackLabel.isHidden = true

        topContainer.backgroundColor = .clear
        topContainer.translatesAutoresizingMaskIntoConstraints = false
        topPane.translatesAutoresizingMaskIntoConstraints = false
        topContainer.addSubview(topPane)
        NSLayoutConstraint.activate([
            topPane.centerXAnchor.constraint(equalTo: topContainer.centerXAnchor),
            topPane.centerYAnchor.constraint(equalTo: topContainer.centerYAnchor),
            topPane.widthAnchor.constraint(equalTo: topContainer.widthAnchor),
            topPane.heightAnchor.constraint(equalTo: topContainer.heightAnchor),
        ])

        let cardsStack = UIStackView(arrangedSubviews: [topContainer, bottomPane])
        cardsStack.axis = .vertical
        cardsStack.spacing = 12
        cardsStack.distribution = .fillEqually

        let outerStack = UIStackView(arrangedSubviews: [fallbackLabel, cardsStack])
        outerStack.axis = .vertical
        outerStack.spacing = 8
        outerStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(outerStack)

        let restingBottom = outerStack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12)
        restingBottom.priority = .defaultHigh

        NSLayoutConstraint.activate([
            outerStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            outerStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            outerStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            outerStack.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            outerStack.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor, constant: -10),
            restingBottom,
        ])
    }

    private func wirePaneActions() {
        topPane.micButton.addTarget(self, action: #selector(topMicTapped), for: .touchUpInside)
        bottomPane.micButton.addTarget(self, action: #selector(bottomMicTapped), for: .touchUpInside)

        topPane.speakButton.addTarget(self, action: #selector(topSpeakTapped), for: .touchUpInside)
        bottomPane.speakButton.addTarget(self, action: #selector(bottomSpeakTapped), for: .touchUpInside)

        topPane.onSubmitText = { [weak self] text in
            self?.appState.submitConversationText(text, from: .top)
        }
        bottomPane.onSubmitText = { [weak self] text in
            self?.appState.submitConversationText(text, from: .bottom)
        }

        topPane.onEditingChanged = { [weak self] _ in
            self?.updateRightBarItems()
        }
        bottomPane.onEditingChanged = { [weak self] _ in
            self?.updateRightBarItems()
        }
    }

    private func bindState() {
        observer.start { [weak self] in
            self?.syncUI()
        }
    }

    private func updateRightBarItems() {
        if topPane.isEditingText || bottomPane.isEditingText {
            navigationItem.rightBarButtonItems = [doneBarButton]
            return
        }
        if appState.conversationTurns.isEmpty {
            navigationItem.rightBarButtonItems = [autoSpeakBarButton, flipBarButton]
        } else {
            navigationItem.rightBarButtonItems = [clearBarButton, autoSpeakBarButton, flipBarButton]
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

        updateRightBarItems()

        let targetTransform: CGAffineTransform = appState.isTopFlipped
            ? CGAffineTransform(rotationAngle: .pi)
            : .identity
        if !hasAppliedInitialTransform {
            hasAppliedInitialTransform = true
            topPane.transform = targetTransform
        } else if topPane.transform != targetTransform {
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
            language: appState.topLanguage,
            autoSwitchKeyboard: appState.autoSwitchKeyboard,
            turn: latestTurn,
            menu: makeLanguageMenu(selected: appState.topLanguage) { [weak self] in self?.appState.topLanguage = $0 },
            isRecording: topRecording,
            isSpeaking: appState.speechSynthesizer.speakingIdentifier == "conv.top"
        )
        bottomPane.update(
            language: appState.bottomLanguage,
            autoSwitchKeyboard: appState.autoSwitchKeyboard,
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
        view.endEditing(true)
        TersoHaptics.light()
        appState.isTopFlipped.toggle()
    }

    @objc private func autoSpeakTapped() {
        appState.autoSpeakConversation.toggle()
    }

    @objc private func dismissKeyboardTapped() {
        view.endEditing(true)
    }

    @objc private func clearTapped() {
        let alert = UIAlertController(title: "清空对话？", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "清空", style: .destructive) { [weak self] _ in
            self?.appState.clearConversation()
            self?.topPane.clearInput()
            self?.bottomPane.clearInput()
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    @objc private func topMicTapped() { toggleMic(side: .top) }
    @objc private func bottomMicTapped() { toggleMic(side: .bottom) }

    private func toggleMic(side: ConversationTurn.SpeakerSide) {
        view.endEditing(true)
        let language = side == .top ? appState.topLanguage : appState.bottomLanguage
        let tag = side == .top ? "conv.top" : "conv.bottom"
        let loc = language.locale ?? Locale(identifier: "zh-Hans")
        appState.speechRecognizer.toggleRecording(locale: loc, tag: tag) { [weak self] transcript in
            if !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self?.appState.submitConversationText(transcript, from: side)
            }
        }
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

// MARK: - Inline Editable Rounded Speaker Card

private final class SpeakerPane: UIView, UITextViewDelegate {
    private let side: ConversationTurn.SpeakerSide
    private let transcript = UITextView()
    private let inputTextView = LocalizedTextView()
    private let emptySpacer = UIView()
    private let languageButton = UIButton(configuration: .plain())
    let speakButton = UIButton(configuration: .plain())
    let micButton = UIButton(configuration: .plain())

    var onSubmitText: ((String) -> Void)?
    var onEditingChanged: ((Bool) -> Void)?

    var isEditingText: Bool { inputTextView.isFirstResponder }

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

        micButton.configuration?.preferredSymbolConfigurationForImage = .init(textStyle: .title2)
        for button in [speakButton, micButton] {
            let hitWidth = button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44)
            hitWidth.priority = .defaultHigh
            hitWidth.isActive = true
        }

        let controls = UIStackView(arrangedSubviews: [languageButton, UIView(), speakButton, micButton])
        controls.alignment = .center
        controls.translatesAutoresizingMaskIntoConstraints = false
        addSubview(controls)

        let topDivider = UIView()
        topDivider.backgroundColor = .separator
        topDivider.translatesAutoresizingMaskIntoConstraints = false
        addSubview(topDivider)

        transcript.backgroundColor = .clear
        transcript.topEdgeEffect.style = .soft
        transcript.isEditable = false
        transcript.isSelectable = true
        transcript.scrollsToTop = false
        transcript.textContainerInset = UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        transcript.textContainer.lineFragmentPadding = 0
        transcript.setContentHuggingPriority(.defaultLow, for: .vertical)
        transcript.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        transcript.isHidden = true
        transcript.translatesAutoresizingMaskIntoConstraints = false

        inputTextView.delegate = self
        inputTextView.backgroundColor = .clear
        inputTextView.font = .systemFont(ofSize: 20, weight: .medium)
        inputTextView.textColor = side == .top ? .label : TersoTheme.uiAccent
        inputTextView.tintColor = side == .top ? .label : TersoTheme.uiAccent
        inputTextView.placeholderColor = side == .top ? .tertiaryLabel : TersoTheme.uiTargetPlaceholder
        inputTextView.returnKeyType = .send
        inputTextView.minHeight = 44
        inputTextView.maxHeight = 96
        inputTextView.setContentHuggingPriority(.required, for: .vertical)
        inputTextView.setContentCompressionResistancePriority(.required, for: .vertical)
        inputTextView.accessibilityIdentifier = side == .top ? "terso.convTopInput" : "terso.convBottomInput"
        inputTextView.translatesAutoresizingMaskIntoConstraints = false

        emptySpacer.backgroundColor = .clear
        emptySpacer.isUserInteractionEnabled = false
        emptySpacer.setContentHuggingPriority(.fittingSizeLevel, for: .vertical)
        emptySpacer.setContentCompressionResistancePriority(.fittingSizeLevel, for: .vertical)
        emptySpacer.translatesAutoresizingMaskIntoConstraints = false

        let bodyStack = UIStackView(arrangedSubviews: [transcript, inputTextView, emptySpacer])
        bodyStack.axis = .vertical
        bodyStack.spacing = 6
        bodyStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bodyStack)
        inputTextView.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

        let tapFocus = UITapGestureRecognizer(target: self, action: #selector(focusInputTapped))
        tapFocus.cancelsTouchesInView = false
        bodyStack.addGestureRecognizer(tapFocus)

        NSLayoutConstraint.activate([
            controls.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            controls.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            controls.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            controls.heightAnchor.constraint(greaterThanOrEqualToConstant: 40),

            topDivider.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 4),
            topDivider.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            topDivider.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            topDivider.heightAnchor.constraint(equalToConstant: 0.5),

            bodyStack.topAnchor.constraint(equalTo: topDivider.bottomAnchor, constant: 10),
            bodyStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            bodyStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            bodyStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ])

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (pane: SpeakerPane, _) in
            pane.renderTranscript()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func focusInputTapped() {
        if !inputTextView.isFirstResponder {
            inputTextView.becomeFirstResponder()
        }
    }

    func clearInput() {
        inputTextView.text = ""
        inputTextView.updatePlaceholderVisibility()
        inputTextView.updateScrollAndHeight()
    }

    func update(
        language: TranslationLanguage,
        autoSwitchKeyboard: Bool,
        turn: ConversationTurn?,
        menu: UIMenu,
        isRecording: Bool,
        isSpeaking: Bool
    ) {
        languageButton.menu = menu
        inputTextView.autoSwitchKeyboardEnabled = autoSwitchKeyboard
        inputTextView.locale = autoSwitchKeyboard ? language.locale : nil
        inputTextView.placeholderText = language.inputPlaceholder
        if inputTextView.isFirstResponder {
            inputTextView.reloadInputViews()
        }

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
            transcript.isHidden = false
            emptySpacer.isHidden = true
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
                .font: UIFont.preferredFont(forTextStyle: .title3), .foregroundColor: UIColor.label,
            ]))
            transcript.isHidden = false
            emptySpacer.isHidden = true
        } else {
            transcript.isHidden = true
            emptySpacer.isHidden = false
        }
        transcript.attributedText = content
    }

    // MARK: - UITextViewDelegate

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard text == "\n", textView.markedTextRange == nil else { return true }
        let trimmed = (textView.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            onSubmitText?(trimmed)
            clearInput()
        } else {
            textView.resignFirstResponder()
        }
        return false
    }

    func textViewDidChange(_ textView: UITextView) {
        inputTextView.updatePlaceholderVisibility()
        inputTextView.updateScrollAndHeight()
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        onEditingChanged?(true)
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        onEditingChanged?(false)
    }
}
