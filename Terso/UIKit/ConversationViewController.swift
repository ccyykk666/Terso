import SwiftUI
import UIKit

/// Native UIKit Face-to-Face Conversation screen:
/// - UIKit owns `UINavigationBar` actions, two equal-height speaker cards with native 180° flip animation,
///   language `UIMenu`s, mic/keyboard buttons, and the modal `LocalizedTextView` input sheet.
/// - SwiftUI is embedded inside each card via `UIHostingController` for crisp live streaming text layout
///   with clean whitespace when empty (zero filler prompt per `copy-v2.md`).
final class ConversationViewController: UIViewController {
    private let appState: AppState
    private let observer = StateObserver()

    private let fallbackLabel = UILabel()

    private var flipBarButton: UIBarButtonItem!
    private var autoSpeakBarButton: UIBarButtonItem!
    private var clearBarButton: UIBarButtonItem!

    private let topPane = SpeakerCardView(side: .top, isPrimaryMic: false)
    private let bottomPane = SpeakerCardView(side: .bottom, isPrimaryMic: true)

    private var topTurnHost: UIHostingController<ConversationTurnBodyView>!
    private var bottomTurnHost: UIHostingController<ConversationTurnBodyView>!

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
        view.backgroundColor = TersoTheme.uiPageBackground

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
        fallbackLabel.font = .preferredFont(forTextStyle: .caption1).withWeight(.medium)
        fallbackLabel.textColor = TersoTheme.uiWarning
        fallbackLabel.isHidden = true

        topTurnHost = UIHostingController(rootView: ConversationTurnBodyView(appState: appState, side: .top))
        topTurnHost.safeAreaRegions = []
        topTurnHost.view.backgroundColor = .clear
        addChild(topTurnHost)
        topPane.installBodyView(topTurnHost.view)
        topTurnHost.didMove(toParent: self)

        bottomTurnHost = UIHostingController(rootView: ConversationTurnBodyView(appState: appState, side: .bottom))
        bottomTurnHost.safeAreaRegions = []
        bottomTurnHost.view.backgroundColor = .clear
        addChild(bottomTurnHost)
        bottomPane.installBodyView(bottomTurnHost.view)
        bottomTurnHost.didMove(toParent: self)

        let panesStack = UIStackView(arrangedSubviews: [topPane, bottomPane])
        panesStack.axis = .vertical
        panesStack.distribution = .fillEqually
        panesStack.spacing = 12
        panesStack.translatesAutoresizingMaskIntoConstraints = false

        let outerStack = UIStackView(arrangedSubviews: [fallbackLabel, panesStack])
        outerStack.axis = .vertical
        outerStack.spacing = 8
        outerStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(outerStack)

        NSLayoutConstraint.activate([
            outerStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            outerStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: TersoTheme.horizontalPadding),
            outerStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -TersoTheme.horizontalPadding),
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

        flipBarButton.tintColor = appState.isTopFlipped ? TersoTheme.uiCobalt : .secondaryLabel
        flipBarButton.accessibilityLabel = appState.isTopFlipped ? "恢复方向" : "翻转"

        autoSpeakBarButton.image = UIImage(systemName: appState.autoSpeakConversation ? "speaker.wave.2.fill" : "speaker.slash")
        autoSpeakBarButton.tintColor = appState.autoSpeakConversation ? TersoTheme.uiCobalt : .secondaryLabel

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
                topPane.transform = targetTransform
            } else {
                UIView.animate(springDuration: 0.38, bounce: 0.18) {
                    self.topPane.transform = targetTransform
                }
            }
        }

        let latestTurn = appState.conversationTurns.last
        let topRecording = appState.speechRecognizer.isRecording && appState.speechRecognizer.activeTag == "conv.top"
        let bottomRecording = appState.speechRecognizer.isRecording && appState.speechRecognizer.activeTag == "conv.bottom"

        let topText = latestTurn.map { $0.side == .top ? $0.sourceText : $0.translatedText } ?? ""
        let bottomText = latestTurn.map { $0.side == .bottom ? $0.sourceText : $0.translatedText } ?? ""

        topPane.update(
            language: appState.topLanguage,
            menu: makeLanguageMenu(selected: appState.topLanguage) { [weak self] in self?.appState.topLanguage = $0 },
            isRecording: topRecording,
            canSpeak: !topText.isEmpty,
            isSpeaking: appState.speechSynthesizer.speakingIdentifier == "conv.top"
        )
        bottomPane.update(
            language: appState.bottomLanguage,
            menu: makeLanguageMenu(selected: appState.bottomLanguage) { [weak self] in self?.appState.bottomLanguage = $0 },
            isRecording: bottomRecording,
            canSpeak: !bottomText.isEmpty,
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

// MARK: - Native UIKit Speaker Card

private final class SpeakerCardView: UIView {
    let side: ConversationTurn.SpeakerSide
    let isPrimaryMic: Bool

    let languageButton = UIButton(type: .system)
    let speakButton = UIButton(type: .system)
    let micButton = UIButton(type: .system)
    let keyboardButton = UIButton(type: .system)
    private let bodyContainer = UIView()

    init(side: ConversationTurn.SpeakerSide, isPrimaryMic: Bool) {
        self.side = side
        self.isPrimaryMic = isPrimaryMic
        super.init(frame: .zero)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        backgroundColor = TersoTheme.uiCardSurface
        layer.cornerRadius = TersoTheme.mainCardRadius
        layer.cornerCurve = .continuous

        languageButton.showsMenuAsPrimaryAction = true

        var speakConfig = UIButton.Configuration.plain()
        speakConfig.image = UIImage(systemName: "speaker.wave.2")
        speakConfig.baseForegroundColor = .secondaryLabel
        speakButton.configuration = speakConfig
        speakButton.accessibilityLabel = "朗读"
        speakButton.isHidden = true

        let topRow = UIStackView(arrangedSubviews: [languageButton, UIView(), speakButton])
        topRow.axis = .horizontal
        topRow.alignment = .center
        topRow.translatesAutoresizingMaskIntoConstraints = false

        bodyContainer.translatesAutoresizingMaskIntoConstraints = false

        micButton.translatesAutoresizingMaskIntoConstraints = false
        keyboardButton.translatesAutoresizingMaskIntoConstraints = false

        var kbConfig = UIButton.Configuration.filled()
        kbConfig.image = UIImage(systemName: "keyboard")
        kbConfig.baseBackgroundColor = TersoTheme.uiNestedSurface
        kbConfig.baseForegroundColor = .secondaryLabel
        kbConfig.cornerStyle = .capsule
        keyboardButton.configuration = kbConfig
        keyboardButton.accessibilityLabel = "输入"

        let bottomRow = UIView()
        bottomRow.translatesAutoresizingMaskIntoConstraints = false
        bottomRow.addSubview(micButton)
        bottomRow.addSubview(keyboardButton)

        addSubview(topRow)
        addSubview(bodyContainer)
        addSubview(bottomRow)

        NSLayoutConstraint.activate([
            topRow.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            topRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            topRow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            topRow.heightAnchor.constraint(equalToConstant: 36),

            bodyContainer.topAnchor.constraint(equalTo: topRow.bottomAnchor, constant: 6),
            bodyContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            bodyContainer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            bodyContainer.bottomAnchor.constraint(equalTo: bottomRow.topAnchor, constant: -8),

            bottomRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            bottomRow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            bottomRow.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
            bottomRow.heightAnchor.constraint(equalToConstant: 52),

            micButton.centerXAnchor.constraint(equalTo: bottomRow.centerXAnchor),
            micButton.centerYAnchor.constraint(equalTo: bottomRow.centerYAnchor),
            micButton.widthAnchor.constraint(equalToConstant: 52),
            micButton.heightAnchor.constraint(equalToConstant: 52),

            keyboardButton.trailingAnchor.constraint(equalTo: bottomRow.trailingAnchor),
            keyboardButton.centerYAnchor.constraint(equalTo: bottomRow.centerYAnchor),
            keyboardButton.widthAnchor.constraint(equalToConstant: 44),
            keyboardButton.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    func installBodyView(_ view: UIView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
            view.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor),
        ])
    }

    func update(
        language: TranslationLanguage,
        menu: UIMenu,
        isRecording: Bool,
        canSpeak: Bool,
        isSpeaking: Bool
    ) {
        var langConfig = UIButton.Configuration.plain()
        var attributed = AttributedString(language.displayName)
        attributed.font = .preferredFont(forTextStyle: .subheadline).withWeight(.semibold)
        attributed.foregroundColor = side == .top ? TersoTheme.uiCobalt : .label
        langConfig.attributedTitle = attributed
        langConfig.image = UIImage(
            systemName: "chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        )?.withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal)
        langConfig.imagePlacement = .trailing
        langConfig.imagePadding = 4
        langConfig.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 2, bottom: 6, trailing: 6)
        languageButton.configuration = langConfig
        languageButton.menu = menu

        speakButton.isHidden = !canSpeak
        var speakConfig = UIButton.Configuration.plain()
        speakConfig.image = UIImage(systemName: isSpeaking ? "waveform" : "speaker.wave.2")
        speakConfig.baseForegroundColor = isSpeaking ? TersoTheme.uiCobalt : .secondaryLabel
        speakButton.configuration = speakConfig

        var micConfig = UIButton.Configuration.filled()
        micConfig.image = UIImage(
            systemName: isRecording ? "stop.fill" : "mic.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .medium)
        )
        micConfig.baseForegroundColor = (isRecording || isPrimaryMic) ? .white : .label
        micConfig.baseBackgroundColor = isRecording
            ? TersoTheme.uiDanger
            : (isPrimaryMic ? TersoTheme.uiCobalt : TersoTheme.uiNestedSurface)
        micConfig.cornerStyle = .capsule
        micButton.configuration = micConfig
        micButton.accessibilityLabel = isRecording ? "停止" : "说话"
    }
}

// MARK: - Embedded SwiftUI Turn Body (zero filler empty state)

private struct ConversationTurnBodyView: View {
    @Bindable var appState: AppState
    let side: ConversationTurn.SpeakerSide

    private var isRecordingThisSide: Bool {
        appState.speechRecognizer.isRecording
            && appState.speechRecognizer.activeTag == (side == .top ? "conv.top" : "conv.bottom")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Spacer(minLength: 0)
            if isRecordingThisSide {
                Text("聆听中…")
                    .font(.headline)
                    .foregroundStyle(TersoTheme.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let turn = appState.conversationTurns.last {
                if turn.side == side {
                    Text(turn.translatedText.isEmpty && turn.isStreaming ? "翻译中…" : turn.translatedText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                    Text(turn.sourceText)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(turn.sourceText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                    Text(turn.translatedText.isEmpty && turn.isStreaming ? "翻译中…" : turn.translatedText)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(side == .top ? TersoTheme.cobalt : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Spacer(minLength: 0)
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        view.backgroundColor = TersoTheme.uiPageBackground

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "取消",
            style: .plain,
            target: self,
            action: #selector(cancelTapped)
        )
        submitItem = UIBarButtonItem(
            title: "翻译",
            style: .done,
            target: self,
            action: #selector(submitTapped)
        )
        submitItem.isEnabled = false
        navigationItem.rightBarButtonItem = submitItem

        let card = UIView()
        card.backgroundColor = TersoTheme.uiCardSurface
        card.layer.cornerRadius = 18
        card.layer.cornerCurve = .continuous
        card.translatesAutoresizingMaskIntoConstraints = false

        textView.delegate = self
        textView.font = .systemFont(ofSize: 20, weight: .medium)
        textView.placeholderText = "输入文本"
        textView.locale = language.locale
        textView.autoSwitchKeyboardEnabled = autoSwitchKeyboard
        textView.accessibilityIdentifier = "terso.conversationTextInput"
        textView.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(textView)
        view.addSubview(card)

        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            card.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            textView.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            textView.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            textView.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            textView.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
        ])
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
