import UIKit

/// Apple Translate–faithful dual-mode bilingual Conversation screen:
/// 1. Side-by-Side (`并排`, default): clean system canvas, staggered white/elevated speech bubbles
///    with direct inline localized typing, top-left "显示方式" menu, top-right "..." menu,
///    and a single centered Apple-teal circular microphone button.
/// 2. Face-to-Face (`面对面`, full-screen modal): hides nav & tab bars, opponent half rotated 180°
///    with top-center teal mic + inverted scrollable bubble, hairline center divider + circular glass swap button,
///    bottom user scrollable bubble + bottom-center teal mic, bottom-left "..." menu, bottom-right "×" exit.
final class ConversationViewController: UIViewController {
    private let appState: AppState
    private let observer = StateObserver()

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let historyStack = UIStackView()
    private let bottomBubble = ConversationInputBubble(side: .bottom, alignment: .trailing)
    private let topBubble = ConversationInputBubble(side: .top, alignment: .leading)
    private let micButton = UIButton(type: .system)

    private var scrollRestingBottom: NSLayoutConstraint!
    private var scrollKeyboardBottom: NSLayoutConstraint!

    private var viewModeBarButton: UIBarButtonItem!
    private var moreBarButton: UIBarButtonItem!
    private var doneBarButton: UIBarButtonItem!

    private var activeVoiceSide: ConversationTurn.SpeakerSide = .bottom
    private var lastTurnSignature: String = ""
    private var presentedFaceToFace: FaceToFaceConversationViewController?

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
        wireActions()
        bindState()
    }

    private func setupNavigationItems() {
        viewModeBarButton = UIBarButtonItem(title: "显示方式", menu: makeViewModeMenu())
        navigationItem.leftBarButtonItem = viewModeBarButton

        moreBarButton = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: makeMoreMenu())
        moreBarButton.accessibilityLabel = "更多"

        doneBarButton = UIBarButtonItem(
            title: "完成",
            style: .prominent,
            target: self,
            action: #selector(dismissKeyboardTapped)
        )
        navigationItem.rightBarButtonItem = moreBarButton
    }

    private func makeViewModeMenu() -> UIMenu {
        let sideBySide = UIAction(
            title: "并排",
            image: UIImage(systemName: "rectangle.split.1x2"),
            state: .on
        ) { _ in }
        let faceToFace = UIAction(
            title: "面对面",
            image: UIImage(systemName: "person.2.wave.2"),
            state: .off
        ) { [weak self] _ in
            self?.presentFaceToFaceMode()
        }
        return UIMenu(children: [sideBySide, faceToFace])
    }

    private func makeMoreMenu() -> UIMenu {
        let autoSpeak = UIAction(
            title: "自动朗读",
            image: UIImage(systemName: appState.autoSpeakConversation ? "speaker.wave.2.fill" : "speaker.slash"),
            state: appState.autoSpeakConversation ? .on : .off
        ) { [weak self] _ in
            self?.appState.autoSpeakConversation.toggle()
        }
        let settings = UIAction(title: "设置", image: UIImage(systemName: "gearshape")) { [weak self] _ in
            self?.appState.shouldOpenAddModelInSettings = false
            self?.appState.isSettingsPresented = true
        }
        var items: [UIMenuElement] = [autoSpeak]
        if !appState.conversationTurns.isEmpty {
            let clear = UIAction(
                title: "清空对话",
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { [weak self] _ in
                self?.confirmClearConversation()
            }
            items.append(clear)
        }
        items.append(settings)
        return UIMenu(children: items)
    }

    private func setupLayout() {
        scrollView.backgroundColor = .clear
        scrollView.clipsToBounds = true
        scrollView.topEdgeEffect.style = .soft
        scrollView.alwaysBounceVertical = true
        scrollView.keyboardDismissMode = .interactive
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        contentStack.axis = .vertical
        contentStack.spacing = 14
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)

        let topFlexibleSpacer = UIView()
        topFlexibleSpacer.backgroundColor = .clear
        topFlexibleSpacer.setContentHuggingPriority(.fittingSizeLevel, for: .vertical)
        topFlexibleSpacer.setContentCompressionResistancePriority(.fittingSizeLevel, for: .vertical)

        historyStack.axis = .vertical
        historyStack.spacing = 12
        historyStack.isHidden = true

        let rightWrap = wrapInputBubble(bottomBubble, alignment: .trailing)
        let leftWrap = wrapInputBubble(topBubble, alignment: .leading)

        contentStack.addArrangedSubview(topFlexibleSpacer)
        contentStack.addArrangedSubview(historyStack)
        contentStack.addArrangedSubview(rightWrap)
        contentStack.addArrangedSubview(leftWrap)

        configureCircularTealMicButton(micButton, isRecording: false)
        micButton.accessibilityLabel = "说话"
        micButton.accessibilityIdentifier = "terso.convSideBySideMic"
        micButton.addTarget(self, action: #selector(micTapped), for: .touchUpInside)
        micButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(micButton)

        scrollRestingBottom = scrollView.bottomAnchor.constraint(equalTo: micButton.topAnchor, constant: -16)
        scrollKeyboardBottom = scrollView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -10)
        scrollKeyboardBottom.isActive = false

        let minContentHeight = contentStack.heightAnchor.constraint(
            greaterThanOrEqualTo: scrollView.frameLayoutGuide.heightAnchor,
            constant: -20
        )
        minContentHeight.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollRestingBottom,

            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 12),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -8),
            contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32),
            minContentHeight,

            micButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            micButton.widthAnchor.constraint(equalToConstant: 64),
            micButton.heightAnchor.constraint(equalToConstant: 64),
            micButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
        ])
    }

    private func wrapInputBubble(_ bubble: UIView, alignment: BubbleHorizontalAlignment) -> UIView {
        let container = UIView()
        container.backgroundColor = .clear
        bubble.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(bubble)

        var constraints: [NSLayoutConstraint] = [
            bubble.topAnchor.constraint(equalTo: container.topAnchor),
            bubble.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            bubble.widthAnchor.constraint(equalTo: container.widthAnchor, multiplier: 0.78),
        ]
        switch alignment {
        case .leading:
            constraints.append(bubble.leadingAnchor.constraint(equalTo: container.leadingAnchor))
        case .trailing:
            constraints.append(bubble.trailingAnchor.constraint(equalTo: container.trailingAnchor))
        }
        NSLayoutConstraint.activate(constraints)
        return container
    }

    private func wrapHistoryBubble(_ bubble: UIView, alignment: BubbleHorizontalAlignment) -> UIView {
        let container = UIView()
        container.backgroundColor = .clear
        bubble.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(bubble)

        var constraints: [NSLayoutConstraint] = [
            bubble.topAnchor.constraint(equalTo: container.topAnchor),
            bubble.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            bubble.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, multiplier: 0.82),
            bubble.widthAnchor.constraint(greaterThanOrEqualToConstant: 180),
        ]
        switch alignment {
        case .leading:
            constraints.append(bubble.leadingAnchor.constraint(equalTo: container.leadingAnchor))
        case .trailing:
            constraints.append(bubble.trailingAnchor.constraint(equalTo: container.trailingAnchor))
        }
        NSLayoutConstraint.activate(constraints)
        return container
    }

    private func wireActions() {
        bottomBubble.onSubmitText = { [weak self] text in
            self?.activeVoiceSide = .bottom
            self?.appState.submitConversationText(text, from: .bottom)
        }
        topBubble.onSubmitText = { [weak self] text in
            self?.activeVoiceSide = .top
            self?.appState.submitConversationText(text, from: .top)
        }
        bottomBubble.onEditingChanged = { [weak self] editing in
            if editing { self?.activeVoiceSide = .bottom }
            self?.updateEditingPresentation(focusedBubble: editing ? self?.bottomBubble : nil)
        }
        topBubble.onEditingChanged = { [weak self] editing in
            if editing { self?.activeVoiceSide = .top }
            self?.updateEditingPresentation(focusedBubble: editing ? self?.topBubble : nil)
        }
        bottomBubble.onHeightChanged = { [weak self] in
            guard let self, self.bottomBubble.isEditingText else { return }
            self.scrollBubbleIntoView(self.bottomBubble)
        }
        topBubble.onHeightChanged = { [weak self] in
            guard let self, self.topBubble.isEditingText else { return }
            self.scrollBubbleIntoView(self.topBubble)
        }
    }

    private func bindState() {
        observer.start { [weak self] in
            self?.syncUI()
        }
    }

    private func updateEditingPresentation(focusedBubble: UIView?) {
        let editing = bottomBubble.isEditingText || topBubble.isEditingText
        updateRightNavItem()

        scrollRestingBottom.isActive = !editing
        scrollKeyboardBottom.isActive = editing
        micButton.isUserInteractionEnabled = !editing

        UIView.animate(withDuration: 0.24, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.micButton.alpha = editing ? 0 : 1
            self.view.layoutIfNeeded()
        } completion: { _ in
            if let focusedBubble, editing {
                self.scrollBubbleIntoView(focusedBubble)
            }
        }
    }

    private func scrollBubbleIntoView(_ bubble: UIView) {
        view.layoutIfNeeded()
        let rect = bubble.convert(bubble.bounds, to: scrollView).insetBy(dx: 0, dy: -8)
        scrollView.scrollRectToVisible(rect, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    private func updateRightNavItem() {
        if bottomBubble.isEditingText || topBubble.isEditingText {
            navigationItem.rightBarButtonItem = doneBarButton
        } else {
            moreBarButton.menu = makeMoreMenu()
            navigationItem.rightBarButtonItem = moreBarButton
        }
    }

    private func syncUI() {
        updateRightNavItem()

        bottomBubble.update(
            language: appState.bottomLanguage,
            autoSwitchKeyboard: appState.autoSwitchKeyboard,
            menu: makeLanguageMenu(selected: appState.bottomLanguage) { [weak self] lang in
                self?.appState.bottomLanguage = lang
            }
        )
        topBubble.update(
            language: appState.topLanguage,
            autoSwitchKeyboard: appState.autoSwitchKeyboard,
            menu: makeLanguageMenu(selected: appState.topLanguage) { [weak self] lang in
                self?.appState.topLanguage = lang
            }
        )

        let isRecording = appState.speechRecognizer.isRecording
            && (appState.speechRecognizer.activeTag == "conv.bottom" || appState.speechRecognizer.activeTag == "conv.top")
        configureCircularTealMicButton(micButton, isRecording: isRecording)
        micButton.accessibilityLabel = isRecording ? "停止" : "说话"

        rebuildHistoryIfNeeded()
    }

    private func rebuildHistoryIfNeeded() {
        let turns = appState.conversationTurns
        let speakingID = appState.speechSynthesizer.speakingIdentifier ?? ""
        let sig = turns.map { "\($0.id.uuidString):\($0.sourceText):\($0.translatedText):\($0.isStreaming)" }.joined(separator: "|") + "#\(speakingID)"
        guard sig != lastTurnSignature else { return }
        let countIncreased = turns.count > historyStack.arrangedSubviews.count
        lastTurnSignature = sig

        historyStack.arrangedSubviews.forEach {
            historyStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        historyStack.isHidden = turns.isEmpty

        for turn in turns {
            let align: BubbleHorizontalAlignment = (turn.side == .bottom) ? .trailing : .leading
            let sourceLang = (turn.side == .bottom) ? appState.bottomLanguage : appState.topLanguage
            let targetLang = (turn.side == .bottom) ? appState.topLanguage : appState.bottomLanguage
            let speakID = "conv.turn.\(turn.id.uuidString)"
            let bubble = ConversationHistoryBubble(
                alignment: align,
                sourceLanguageName: sourceLang.shortName,
                targetLanguageName: targetLang.shortName,
                sourceText: turn.sourceText,
                translatedText: turn.isStreaming && turn.translatedText.isEmpty ? "翻译中…" : turn.translatedText,
                isSpeaking: speakingID == speakID,
                onSpeak: { [weak self] in
                    guard !turn.translatedText.isEmpty else { return }
                    self?.appState.speechSynthesizer.toggleSpeak(
                        turn.translatedText,
                        language: targetLang,
                        identifier: speakID
                    )
                }
            )
            historyStack.addArrangedSubview(wrapHistoryBubble(bubble, alignment: align))
        }

        if countIncreased {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.view.layoutIfNeeded()
                let maxY = max(0, self.scrollView.contentSize.height - self.scrollView.bounds.height)
                self.scrollView.setContentOffset(CGPoint(x: 0, y: maxY), animated: !UIAccessibility.isReduceMotionEnabled)
            }
        }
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

    private func presentFaceToFaceMode() {
        view.endEditing(true)
        let f2f = FaceToFaceConversationViewController(appState: appState)
        f2f.modalPresentationStyle = .fullScreen
        f2f.modalTransitionStyle = .crossDissolve
        presentedFaceToFace = f2f
        present(f2f, animated: true)
    }

    private func confirmClearConversation() {
        let alert = UIAlertController(title: "清空对话？", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "清空", style: .destructive) { [weak self] _ in
            self?.appState.clearConversation()
            self?.bottomBubble.clearInput()
            self?.topBubble.clearInput()
        })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(alert, animated: true)
    }

    @objc private func dismissKeyboardTapped() {
        view.endEditing(true)
    }

    @objc private func micTapped() {
        view.endEditing(true)
        let side = activeVoiceSide
        let language = (side == .bottom) ? appState.bottomLanguage : appState.topLanguage
        let tag = (side == .bottom) ? "conv.bottom" : "conv.top"
        let loc = language.locale ?? Locale(identifier: "zh-Hans")
        let bubble = (side == .bottom) ? bottomBubble : topBubble
        appState.speechRecognizer.toggleRecording(
            locale: loc,
            tag: tag,
            onPartialResult: { [weak bubble] transcript in
                bubble?.setDraftText(transcript)
            },
            onFinalResult: { [weak self, weak bubble] transcript in
                bubble?.clearInput()
                if !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self?.appState.submitConversationText(transcript, from: side)
                }
            }
        )
    }
}

// MARK: - Full-Screen Face-to-Face View (1:1 Apple Translate Reference 2)

final class FaceToFaceConversationViewController: UIViewController {
    private let appState: AppState
    private let observer = StateObserver()

    private let topContainer = UIView()
    private let topHalfView = UIView()
    private let topScrollView = UIScrollView()

    private let bottomHalfView = UIView()
    private let bottomScrollView = UIScrollView()

    private let topMicButton = UIButton(type: .system)
    private let bottomMicButton = UIButton(type: .system)
    private let topBubble = FaceToFaceBubble(side: .top, alignment: .trailing)
    private let bottomBubble = FaceToFaceBubble(side: .bottom, alignment: .trailing)

    private let centerLine = UIView()
    private let swapButton = UIButton(type: .system)
    private let moreButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)
    private let doneEditingButton = UIButton(type: .system)

    private var bottomScrollRestingBottom: NSLayoutConstraint!
    private var bottomScrollKeyboardBottom: NSLayoutConstraint!
    private var bottomHalfRestingTop: NSLayoutConstraint!
    private var bottomHalfEditingTop: NSLayoutConstraint!

    private var isOpponentInverted = true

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
        view.backgroundColor = .systemGroupedBackground
        setupLayout()
        wireActions()
        applyTopRotation(animated: false)
        bindState()
    }

    private func setupLayout() {
        // Hard clip each half so text can NEVER bleed across centerLine or into swapButton.
        topContainer.backgroundColor = .clear
        topContainer.clipsToBounds = true
        topContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topContainer)

        topHalfView.backgroundColor = .clear
        topHalfView.clipsToBounds = true
        topHalfView.translatesAutoresizingMaskIntoConstraints = false
        topContainer.addSubview(topHalfView)

        bottomHalfView.backgroundColor = .clear
        bottomHalfView.clipsToBounds = true
        bottomHalfView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bottomHalfView)

        centerLine.backgroundColor = .separator.withAlphaComponent(0.55)
        centerLine.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(centerLine)

        var swapConfig = UIButton.Configuration.glass()
        swapConfig.cornerStyle = .capsule
        swapConfig.image = UIImage(systemName: "arrow.up.arrow.down")
        swapConfig.baseForegroundColor = .label
        swapButton.configuration = swapConfig
        swapButton.accessibilityLabel = "互换语言"
        swapButton.accessibilityIdentifier = "terso.flipTopButton"
        swapButton.addTarget(self, action: #selector(swapOrFlipTapped), for: .touchUpInside)
        swapButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(swapButton)

        // Top half (rotated 180° for opponent): own clipped scrollView + topMicButton
        configureCircularTealMicButton(topMicButton, isRecording: false)
        topMicButton.accessibilityLabel = "对方说话"
        topMicButton.addTarget(self, action: #selector(topMicTapped), for: .touchUpInside)
        topMicButton.translatesAutoresizingMaskIntoConstraints = false
        topHalfView.addSubview(topMicButton)

        setupHalfScrollView(topScrollView, in: topHalfView, holding: topBubble)

        // Bottom half (upright for user): own clipped scrollView + bottomMicButton + "..." + "×"
        configureCircularTealMicButton(bottomMicButton, isRecording: false)
        bottomMicButton.accessibilityLabel = "我方说话"
        bottomMicButton.addTarget(self, action: #selector(bottomMicTapped), for: .touchUpInside)
        bottomMicButton.translatesAutoresizingMaskIntoConstraints = false
        bottomHalfView.addSubview(bottomMicButton)

        setupHalfScrollView(bottomScrollView, in: bottomHalfView, holding: bottomBubble)

        var moreConfig = UIButton.Configuration.glass()
        moreConfig.cornerStyle = .capsule
        moreConfig.image = UIImage(systemName: "ellipsis")
        moreConfig.baseForegroundColor = .label
        moreButton.configuration = moreConfig
        moreButton.showsMenuAsPrimaryAction = true
        moreButton.accessibilityLabel = "更多"
        moreButton.translatesAutoresizingMaskIntoConstraints = false
        bottomHalfView.addSubview(moreButton)

        var closeConfig = UIButton.Configuration.glass()
        closeConfig.cornerStyle = .capsule
        closeConfig.image = UIImage(systemName: "xmark")
        closeConfig.baseForegroundColor = .label
        closeButton.configuration = closeConfig
        closeButton.accessibilityLabel = "退出面对面"
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        bottomHalfView.addSubview(closeButton)

        var doneCfg = UIButton.Configuration.prominentGlass()
        doneCfg.cornerStyle = .capsule
        doneCfg.title = "完成"
        doneCfg.baseBackgroundColor = TersoTheme.uiConversationTeal
        doneCfg.baseForegroundColor = .white
        doneCfg.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 14, bottom: 7, trailing: 14)
        doneEditingButton.configuration = doneCfg
        doneEditingButton.alpha = 0
        doneEditingButton.isUserInteractionEnabled = false
        doneEditingButton.addTarget(self, action: #selector(dismissKeyboardTapped), for: .touchUpInside)
        doneEditingButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(doneEditingButton)

        bottomHalfRestingTop = bottomHalfView.topAnchor.constraint(equalTo: centerLine.bottomAnchor)
        bottomHalfEditingTop = bottomHalfView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 48)
        bottomHalfEditingTop.isActive = false

        bottomScrollRestingBottom = bottomScrollView.bottomAnchor.constraint(equalTo: bottomMicButton.topAnchor, constant: -16)
        bottomScrollKeyboardBottom = bottomScrollView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -10)
        bottomScrollKeyboardBottom.isActive = false

        NSLayoutConstraint.activate([
            centerLine.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            centerLine.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
            centerLine.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -18),
            centerLine.heightAnchor.constraint(equalToConstant: 0.5),

            swapButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            swapButton.centerYAnchor.constraint(equalTo: centerLine.centerYAnchor),
            swapButton.widthAnchor.constraint(equalToConstant: 44),
            swapButton.heightAnchor.constraint(equalToConstant: 44),

            topContainer.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topContainer.bottomAnchor.constraint(equalTo: centerLine.topAnchor),

            topHalfView.centerXAnchor.constraint(equalTo: topContainer.centerXAnchor),
            topHalfView.centerYAnchor.constraint(equalTo: topContainer.centerYAnchor),
            topHalfView.widthAnchor.constraint(equalTo: topContainer.widthAnchor),
            topHalfView.heightAnchor.constraint(equalTo: topContainer.heightAnchor),

            bottomHalfRestingTop,
            bottomHalfView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomHalfView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomHalfView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            // Inside topHalfView (upright coordinates before 180° rotation: bottom = top edge of screen)
            topMicButton.centerXAnchor.constraint(equalTo: topHalfView.centerXAnchor),
            topMicButton.bottomAnchor.constraint(equalTo: topHalfView.bottomAnchor, constant: -14),
            topMicButton.widthAnchor.constraint(equalToConstant: 64),
            topMicButton.heightAnchor.constraint(equalToConstant: 64),

            // 32pt clearance from topHalfView.topAnchor guarantees zero overlap with the 44pt center swapButton
            topScrollView.topAnchor.constraint(equalTo: topHalfView.topAnchor, constant: 32),
            topScrollView.leadingAnchor.constraint(equalTo: topHalfView.leadingAnchor),
            topScrollView.trailingAnchor.constraint(equalTo: topHalfView.trailingAnchor),
            topScrollView.bottomAnchor.constraint(equalTo: topMicButton.topAnchor, constant: -16),

            // Inside bottomHalfView
            bottomMicButton.centerXAnchor.constraint(equalTo: bottomHalfView.centerXAnchor),
            bottomMicButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            bottomMicButton.widthAnchor.constraint(equalToConstant: 64),
            bottomMicButton.heightAnchor.constraint(equalToConstant: 64),

            bottomScrollView.topAnchor.constraint(equalTo: bottomHalfView.topAnchor, constant: 32),
            bottomScrollView.leadingAnchor.constraint(equalTo: bottomHalfView.leadingAnchor),
            bottomScrollView.trailingAnchor.constraint(equalTo: bottomHalfView.trailingAnchor),
            bottomScrollRestingBottom,

            // Vertically centered on the same axis as bottomMicButton
            moreButton.leadingAnchor.constraint(equalTo: bottomHalfView.leadingAnchor, constant: 24),
            moreButton.centerYAnchor.constraint(equalTo: bottomMicButton.centerYAnchor),
            moreButton.widthAnchor.constraint(equalToConstant: 44),
            moreButton.heightAnchor.constraint(equalToConstant: 44),

            closeButton.trailingAnchor.constraint(equalTo: bottomHalfView.trailingAnchor, constant: -24),
            closeButton.centerYAnchor.constraint(equalTo: bottomMicButton.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),

            doneEditingButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            doneEditingButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -18),
        ])
    }

    private func setupHalfScrollView(_ scrollView: UIScrollView, in container: UIView, holding bubble: UIView) {
        scrollView.backgroundColor = .clear
        scrollView.clipsToBounds = true
        scrollView.alwaysBounceVertical = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.keyboardDismissMode = .interactive
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(scrollView)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .trailing
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)

        let flexSpacer = UIView()
        flexSpacer.backgroundColor = .clear
        flexSpacer.setContentHuggingPriority(.fittingSizeLevel, for: .vertical)
        flexSpacer.setContentCompressionResistancePriority(.fittingSizeLevel, for: .vertical)

        stack.addArrangedSubview(flexSpacer)
        stack.addArrangedSubview(bubble)

        let minHeight = stack.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.frameLayoutGuide.heightAnchor, constant: -8)
        minHeight.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 4),
            stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -18),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -4),
            stack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -36),
            minHeight,

            bubble.widthAnchor.constraint(equalTo: stack.widthAnchor, multiplier: 0.78),
        ])
    }

    private func wireActions() {
        topBubble.onSubmitText = { [weak self] text in
            self?.appState.submitConversationText(text, from: .top)
        }
        bottomBubble.onSubmitText = { [weak self] text in
            self?.appState.submitConversationText(text, from: .bottom)
        }
        topBubble.onSpeak = { [weak self] in
            self?.speak(side: .top)
        }
        bottomBubble.onSpeak = { [weak self] in
            self?.speak(side: .bottom)
        }
        topBubble.onEditingChanged = { [weak self] _ in
            self?.updateKeyboardPresentation()
        }
        bottomBubble.onEditingChanged = { [weak self] _ in
            self?.updateKeyboardPresentation()
        }
    }

    private func updateKeyboardPresentation() {
        let editingBottom = bottomBubble.isEditingText
        let editingTop = topBubble.isEditingText
        let anyEditing = editingBottom || editingTop

        bottomHalfRestingTop.isActive = !editingBottom
        bottomHalfEditingTop.isActive = editingBottom
        bottomScrollRestingBottom.isActive = !editingBottom
        bottomScrollKeyboardBottom.isActive = editingBottom

        doneEditingButton.isUserInteractionEnabled = anyEditing
        bottomMicButton.isUserInteractionEnabled = !anyEditing
        moreButton.isUserInteractionEnabled = !anyEditing
        closeButton.isUserInteractionEnabled = !anyEditing
        swapButton.isUserInteractionEnabled = !anyEditing

        UIView.animate(withDuration: 0.24, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.doneEditingButton.alpha = anyEditing ? 1 : 0
            self.bottomMicButton.alpha = anyEditing ? 0 : 1
            self.moreButton.alpha = anyEditing ? 0 : 1
            self.closeButton.alpha = anyEditing ? 0 : 1
            self.centerLine.alpha = editingBottom ? 0 : 1
            self.swapButton.alpha = editingBottom ? 0 : 1
            self.topContainer.alpha = editingBottom ? 0.08 : 1
            self.view.layoutIfNeeded()
        }
    }

    private func bindState() {
        observer.start { [weak self] in
            self?.syncUI()
        }
    }

    private func syncUI() {
        let latest = appState.conversationTurns.last
        let topRecording = appState.speechRecognizer.isRecording && appState.speechRecognizer.activeTag == "conv.top"
        let bottomRecording = appState.speechRecognizer.isRecording && appState.speechRecognizer.activeTag == "conv.bottom"

        configureCircularTealMicButton(topMicButton, isRecording: topRecording)
        configureCircularTealMicButton(bottomMicButton, isRecording: bottomRecording)

        topBubble.update(
            language: appState.topLanguage,
            autoSwitchKeyboard: appState.autoSwitchKeyboard,
            turn: latest,
            menu: makeLanguageMenu(selected: appState.topLanguage) { [weak self] in self?.appState.topLanguage = $0 },
            isRecording: topRecording,
            isSpeaking: appState.speechSynthesizer.speakingIdentifier == "conv.top"
        )
        bottomBubble.update(
            language: appState.bottomLanguage,
            autoSwitchKeyboard: appState.autoSwitchKeyboard,
            turn: latest,
            menu: makeLanguageMenu(selected: appState.bottomLanguage) { [weak self] in self?.appState.bottomLanguage = $0 },
            isRecording: bottomRecording,
            isSpeaking: appState.speechSynthesizer.speakingIdentifier == "conv.bottom"
        )

        moreButton.menu = makeMoreMenu()
    }

    private func makeLanguageMenu(
        selected: TranslationLanguage,
        onSelect: @escaping (TranslationLanguage) -> Void
    ) -> UIMenu {
        UIMenu(children: TranslationLanguage.concreteLanguages.map { lang in
            UIAction(title: lang.displayName, state: lang == selected ? .on : .off) { _ in
                onSelect(lang)
            }
        })
    }

    private func makeMoreMenu() -> UIMenu {
        let autoSpeak = UIAction(
            title: "自动朗读",
            image: UIImage(systemName: appState.autoSpeakConversation ? "speaker.wave.2.fill" : "speaker.slash"),
            state: appState.autoSpeakConversation ? .on : .off
        ) { [weak self] _ in
            self?.appState.autoSpeakConversation.toggle()
        }
        let flipToggle = UIAction(
            title: isOpponentInverted ? "取消上方倒置" : "恢复面对面倒置",
            image: UIImage(systemName: "arrow.up.and.down.text.horizontal")
        ) { [weak self] _ in
            guard let self else { return }
            self.isOpponentInverted.toggle()
            self.applyTopRotation(animated: true)
        }
        let sideBySide = UIAction(title: "切换并排视图", image: UIImage(systemName: "rectangle.split.1x2")) { [weak self] _ in
            self?.dismiss(animated: true)
        }
        var items: [UIMenuElement] = [autoSpeak, flipToggle, sideBySide]
        if !appState.conversationTurns.isEmpty {
            items.append(UIAction(
                title: "清空对话",
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { [weak self] _ in
                self?.appState.clearConversation()
                self?.topBubble.clearInput()
                self?.bottomBubble.clearInput()
            })
        }
        return UIMenu(children: items)
    }

    private func applyTopRotation(animated: Bool) {
        let target: CGAffineTransform = isOpponentInverted ? CGAffineTransform(rotationAngle: .pi) : .identity
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(springDuration: 0.40, bounce: 0.14) {
                self.topHalfView.transform = target
            }
        } else {
            topHalfView.transform = target
        }
    }

    @objc private func swapOrFlipTapped() {
        view.endEditing(true)
        TersoHaptics.light()
        let oldTop = appState.topLanguage
        appState.topLanguage = appState.bottomLanguage
        appState.bottomLanguage = oldTop
    }

    @objc private func dismissKeyboardTapped() {
        view.endEditing(true)
    }

    @objc private func topMicTapped() { toggleMic(side: .top) }
    @objc private func bottomMicTapped() { toggleMic(side: .bottom) }

    private func toggleMic(side: ConversationTurn.SpeakerSide) {
        view.endEditing(true)
        let language = (side == .top) ? appState.topLanguage : appState.bottomLanguage
        let tag = (side == .top) ? "conv.top" : "conv.bottom"
        let loc = language.locale ?? Locale(identifier: "zh-Hans")
        let bubble = (side == .top) ? topBubble : bottomBubble
        appState.speechRecognizer.toggleRecording(
            locale: loc,
            tag: tag,
            onPartialResult: { [weak bubble] transcript in
                bubble?.setDraftText(transcript)
            },
            onFinalResult: { [weak self, weak bubble] transcript in
                bubble?.clearInput()
                if !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self?.appState.submitConversationText(transcript, from: side)
                }
            }
        )
    }

    private func speak(side: ConversationTurn.SpeakerSide) {
        guard let turn = appState.conversationTurns.last else { return }
        let text = (turn.side == side) ? turn.sourceText : turn.translatedText
        guard !text.isEmpty else { return }
        let language = (side == .top) ? appState.topLanguage : appState.bottomLanguage
        appState.speechSynthesizer.toggleSpeak(text, language: language, identifier: "conv.\(side)")
    }

    @objc private func closeTapped() {
        view.endEditing(true)
        dismiss(animated: true)
    }
}

// MARK: - Shared Apple Translate Speech Bubble Components

private enum BubbleHorizontalAlignment {
    case leading
    case trailing
}

@MainActor
private func configureCircularTealMicButton(_ button: UIButton, isRecording: Bool) {
    var config = UIButton.Configuration.filled()
    config.cornerStyle = .capsule
    config.baseBackgroundColor = isRecording ? .systemRed : TersoTheme.uiConversationTeal
    config.baseForegroundColor = .white
    config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 24, weight: .medium)
    config.image = UIImage(systemName: isRecording ? "stop.fill" : "mic.fill")
    button.configuration = config
}

private class SpeechBubbleContainerView: UIView {
    private let alignment: BubbleHorizontalAlignment
    private let shapeLayer = CAShapeLayer()
    private let maskShapeLayer = CAShapeLayer()
    let bubbleContentView = UIView()

    init(alignment: BubbleHorizontalAlignment) {
        self.alignment = alignment
        super.init(frame: .zero)
        backgroundColor = .clear
        layer.insertSublayer(shapeLayer, at: 0)

        // Strict bubble-shaped clip container guarantees NO text or control can ever bleed outside.
        bubbleContentView.backgroundColor = .clear
        bubbleContentView.clipsToBounds = true
        bubbleContentView.layer.mask = maskShapeLayer
        bubbleContentView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bubbleContentView)
        NSLayoutConstraint.activate([
            bubbleContentView.topAnchor.constraint(equalTo: topAnchor),
            bubbleContentView.leadingAnchor.constraint(equalTo: leadingAnchor),
            bubbleContentView.trailingAnchor.constraint(equalTo: trailingAnchor),
            bubbleContentView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        applyColors()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: SpeechBubbleContainerView, _) in
            v.applyColors()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let cgPath = makeBubblePath(in: bounds).cgPath
        shapeLayer.frame = bounds
        shapeLayer.path = cgPath
        maskShapeLayer.frame = bounds
        maskShapeLayer.path = cgPath
    }

    private func applyColors() {
        shapeLayer.fillColor = UIColor.secondarySystemGroupedBackground.resolvedColor(with: traitCollection).cgColor
        if traitCollection.userInterfaceStyle == .light {
            shapeLayer.shadowColor = UIColor.black.cgColor
            shapeLayer.shadowOpacity = 0.04
            shapeLayer.shadowRadius = 8
            shapeLayer.shadowOffset = CGSize(width: 0, height: 2)
        } else {
            shapeLayer.shadowOpacity = 0
        }
    }

    /// Crisp Apple Translate rounded speech bubble with a subtle tail corner on the speaker's side.
    private func makeBubblePath(in rect: CGRect) -> UIBezierPath {
        guard rect.width > 2, rect.height > 2 else { return UIBezierPath(rect: rect) }
        let r = min(20, rect.width / 2, rect.height / 2)
        let tailR = min(5, r)
        let path = UIBezierPath()
        let minX = rect.minX, maxX = rect.maxX, minY = rect.minY, maxY = rect.maxY
        let blR = (alignment == .leading) ? tailR : r
        let brR = (alignment == .trailing) ? tailR : r

        path.move(to: CGPoint(x: minX + r, y: minY))
        path.addLine(to: CGPoint(x: maxX - r, y: minY))
        path.addArc(withCenter: CGPoint(x: maxX - r, y: minY + r), radius: r, startAngle: -.pi / 2, endAngle: 0, clockwise: true)
        path.addLine(to: CGPoint(x: maxX, y: maxY - brR))
        path.addArc(withCenter: CGPoint(x: maxX - brR, y: maxY - brR), radius: brR, startAngle: 0, endAngle: .pi / 2, clockwise: true)
        path.addLine(to: CGPoint(x: minX + blR, y: maxY))
        path.addArc(withCenter: CGPoint(x: minX + blR, y: maxY - blR), radius: blR, startAngle: .pi / 2, endAngle: .pi, clockwise: true)
        path.addLine(to: CGPoint(x: minX, y: minY + r))
        path.addArc(withCenter: CGPoint(x: minX + r, y: minY + r), radius: r, startAngle: .pi, endAngle: -.pi / 2, clockwise: true)
        path.close()
        return path
    }
}

private final class ConversationInputBubble: SpeechBubbleContainerView, UITextViewDelegate {
    private let languageButton = UIButton(configuration: .plain())
    private let inputTextView = LocalizedTextView()

    var onSubmitText: ((String) -> Void)?
    var onEditingChanged: ((Bool) -> Void)?
    var onHeightChanged: (() -> Void)?
    var isEditingText: Bool { inputTextView.isFirstResponder }

    init(side: ConversationTurn.SpeakerSide, alignment: BubbleHorizontalAlignment) {
        super.init(alignment: alignment)

        var langConfig = UIButton.Configuration.plain()
        langConfig.titleLineBreakMode = .byTruncatingTail
        langConfig.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
        langConfig.baseForegroundColor = .secondaryLabel
        langConfig.image = UIImage(
            systemName: "chevron.up.chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        )
        langConfig.imagePlacement = .trailing
        langConfig.imagePadding = 4
        langConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 15, weight: .medium)
            return out
        }
        languageButton.configuration = langConfig
        languageButton.showsMenuAsPrimaryAction = true
        languageButton.changesSelectionAsPrimaryAction = true
        languageButton.contentHorizontalAlignment = .leading
        languageButton.setContentCompressionResistancePriority(.required, for: .vertical)
        languageButton.translatesAutoresizingMaskIntoConstraints = false
        bubbleContentView.addSubview(languageButton)

        inputTextView.delegate = self
        inputTextView.backgroundColor = .clear
        inputTextView.font = .systemFont(ofSize: 21, weight: .semibold)
        inputTextView.textColor = .label
        inputTextView.tintColor = TersoTheme.uiConversationTeal
        inputTextView.placeholderColor = .tertiaryLabel
        inputTextView.returnKeyType = .send
        inputTextView.minHeight = 32
        inputTextView.maxHeight = 110
        inputTextView.accessibilityIdentifier = (side == .top) ? "terso.convTopInput" : "terso.convBottomInput"
        inputTextView.translatesAutoresizingMaskIntoConstraints = false
        bubbleContentView.addSubview(inputTextView)

        let tapFocus = UITapGestureRecognizer(target: self, action: #selector(focusTapped))
        tapFocus.cancelsTouchesInView = false
        bubbleContentView.addGestureRecognizer(tapFocus)

        NSLayoutConstraint.activate([
            languageButton.topAnchor.constraint(equalTo: bubbleContentView.topAnchor, constant: 14),
            languageButton.leadingAnchor.constraint(equalTo: bubbleContentView.leadingAnchor, constant: 16),
            languageButton.trailingAnchor.constraint(lessThanOrEqualTo: bubbleContentView.trailingAnchor, constant: -16),

            inputTextView.topAnchor.constraint(equalTo: languageButton.bottomAnchor, constant: 6),
            inputTextView.leadingAnchor.constraint(equalTo: bubbleContentView.leadingAnchor, constant: 16),
            inputTextView.trailingAnchor.constraint(equalTo: bubbleContentView.trailingAnchor, constant: -16),
            inputTextView.bottomAnchor.constraint(equalTo: bubbleContentView.bottomAnchor, constant: -14),
        ])
    }

    @objc private func focusTapped() {
        if !inputTextView.isFirstResponder {
            inputTextView.becomeFirstResponder()
        }
    }

    func setDraftText(_ text: String) {
        inputTextView.text = text
        inputTextView.updatePlaceholderVisibility()
        inputTextView.updateScrollAndHeight()
        onHeightChanged?()
    }

    func clearInput() {
        inputTextView.text = ""
        inputTextView.updatePlaceholderVisibility()
        inputTextView.updateScrollAndHeight()
    }

    func update(language: TranslationLanguage, autoSwitchKeyboard: Bool, menu: UIMenu) {
        languageButton.menu = menu
        languageButton.configuration?.title = language.displayName
        inputTextView.autoSwitchKeyboardEnabled = autoSwitchKeyboard
        inputTextView.locale = autoSwitchKeyboard ? language.locale : nil
        inputTextView.placeholderText = language.inputPlaceholder
        if inputTextView.isFirstResponder {
            inputTextView.reloadInputViews()
        }
    }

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
        onHeightChanged?()
    }

    func textViewDidBeginEditing(_ textView: UITextView) { onEditingChanged?(true) }
    func textViewDidEndEditing(_ textView: UITextView) { onEditingChanged?(false) }
}

private final class ConversationHistoryBubble: SpeechBubbleContainerView {
    init(
        alignment: BubbleHorizontalAlignment,
        sourceLanguageName: String,
        targetLanguageName: String,
        sourceText: String,
        translatedText: String,
        isSpeaking: Bool,
        onSpeak: @escaping () -> Void
    ) {
        super.init(alignment: alignment)

        let sourceLabel = UILabel()
        sourceLabel.text = sourceText
        sourceLabel.font = .systemFont(ofSize: 15, weight: .medium)
        sourceLabel.textColor = .secondaryLabel
        sourceLabel.numberOfLines = 0
        sourceLabel.lineBreakMode = .byWordWrapping
        sourceLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        let translatedLabel = UILabel()
        translatedLabel.text = translatedText
        translatedLabel.font = .systemFont(ofSize: 19, weight: .semibold)
        translatedLabel.textColor = .label
        translatedLabel.numberOfLines = 0
        translatedLabel.lineBreakMode = .byWordWrapping
        translatedLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        let metaLabel = UILabel()
        metaLabel.text = "\(sourceLanguageName) → \(targetLanguageName)"
        metaLabel.font = .preferredFont(forTextStyle: .caption2)
        metaLabel.textColor = .tertiaryLabel
        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let spacer = UIView()
        spacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.fittingSizeLevel, for: .horizontal)

        var speakCfg = UIButton.Configuration.plain()
        speakCfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 2)
        speakCfg.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        speakCfg.image = UIImage(systemName: isSpeaking ? "waveform" : "speaker.wave.2")
        speakCfg.baseForegroundColor = isSpeaking ? TersoTheme.uiConversationTeal : .secondaryLabel
        let speakBtn = UIButton(configuration: speakCfg)
        speakBtn.accessibilityLabel = isSpeaking ? "停止朗读" : "朗读"
        speakBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        speakBtn.addAction(UIAction { _ in onSpeak() }, for: .primaryActionTriggered)

        let footerRow = UIStackView(arrangedSubviews: [metaLabel, spacer, speakBtn])
        footerRow.axis = .horizontal
        footerRow.alignment = .center
        footerRow.spacing = 6

        let stack = UIStackView(arrangedSubviews: [sourceLabel, translatedLabel, footerRow])
        stack.axis = .vertical
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        bubbleContentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: bubbleContentView.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: bubbleContentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: bubbleContentView.trailingAnchor, constant: -14),
            stack.bottomAnchor.constraint(equalTo: bubbleContentView.bottomAnchor, constant: -10),
        ])
    }
}

private final class FaceToFaceBubble: SpeechBubbleContainerView, UITextViewDelegate {
    private let side: ConversationTurn.SpeakerSide
    private let languageButton = UIButton(configuration: .plain())
    private let speakButton = UIButton(configuration: .plain())
    private let transcriptLabel = UILabel()
    private let inputDivider = UIView()
    private let inputTextView = LocalizedTextView()

    var onSubmitText: ((String) -> Void)?
    var onSpeak: (() -> Void)?
    var onEditingChanged: ((Bool) -> Void)?
    var isEditingText: Bool { inputTextView.isFirstResponder }

    init(side: ConversationTurn.SpeakerSide, alignment: BubbleHorizontalAlignment) {
        self.side = side
        super.init(alignment: alignment)

        var langConfig = UIButton.Configuration.plain()
        langConfig.titleLineBreakMode = .byTruncatingTail
        langConfig.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
        langConfig.baseForegroundColor = .secondaryLabel
        langConfig.image = UIImage(
            systemName: "chevron.up.chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        )
        langConfig.imagePlacement = .trailing
        langConfig.imagePadding = 4
        langConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 15, weight: .medium)
            return out
        }
        languageButton.configuration = langConfig
        languageButton.showsMenuAsPrimaryAction = true
        languageButton.changesSelectionAsPrimaryAction = true
        languageButton.contentHorizontalAlignment = .leading
        languageButton.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        let headerSpacer = UIView()
        headerSpacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        headerSpacer.setContentCompressionResistancePriority(.fittingSizeLevel, for: .horizontal)

        var speakCfg = UIButton.Configuration.plain()
        speakCfg.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 0)
        speakCfg.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        speakCfg.image = UIImage(systemName: "speaker.wave.2")
        speakButton.configuration = speakCfg
        speakButton.isHidden = true
        speakButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        speakButton.addAction(UIAction { [weak self] _ in self?.onSpeak?() }, for: .primaryActionTriggered)

        let header = UIStackView(arrangedSubviews: [languageButton, headerSpacer, speakButton])
        header.axis = .horizontal
        header.alignment = .center
        header.spacing = 6

        transcriptLabel.font = .systemFont(ofSize: 21, weight: .semibold)
        transcriptLabel.textColor = .label
        transcriptLabel.numberOfLines = 0
        transcriptLabel.lineBreakMode = .byWordWrapping
        transcriptLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        transcriptLabel.isHidden = true

        inputDivider.backgroundColor = .separator.withAlphaComponent(0.35)
        inputDivider.isHidden = true
        inputDivider.heightAnchor.constraint(equalToConstant: 0.5).isActive = true

        inputTextView.delegate = self
        inputTextView.backgroundColor = .clear
        inputTextView.font = .systemFont(ofSize: 20, weight: .semibold)
        inputTextView.textColor = .label
        inputTextView.tintColor = TersoTheme.uiConversationTeal
        inputTextView.placeholderColor = .tertiaryLabel
        inputTextView.returnKeyType = .send
        inputTextView.minHeight = 30
        inputTextView.maxHeight = 84

        let stack = UIStackView(arrangedSubviews: [header, transcriptLabel, inputDivider, inputTextView])
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        bubbleContentView.addSubview(stack)

        let tapFocus = UITapGestureRecognizer(target: self, action: #selector(focusTapped))
        tapFocus.cancelsTouchesInView = false
        bubbleContentView.addGestureRecognizer(tapFocus)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: bubbleContentView.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: bubbleContentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: bubbleContentView.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: bubbleContentView.bottomAnchor, constant: -14),
        ])
    }

    @objc private func focusTapped() {
        if !inputTextView.isFirstResponder {
            inputTextView.becomeFirstResponder()
        }
    }

    func setDraftText(_ text: String) {
        inputTextView.text = text
        inputTextView.updatePlaceholderVisibility()
        inputTextView.updateScrollAndHeight()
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
        languageButton.configuration?.title = language.displayName
        inputTextView.autoSwitchKeyboardEnabled = autoSwitchKeyboard
        inputTextView.locale = autoSwitchKeyboard ? language.locale : nil
        inputTextView.placeholderText = language.inputPlaceholder
        if inputTextView.isFirstResponder {
            inputTextView.reloadInputViews()
        }

        if isRecording {
            transcriptLabel.text = "聆听中…"
            transcriptLabel.textColor = .systemRed
            transcriptLabel.isHidden = false
            inputDivider.isHidden = false
            speakButton.isHidden = true
        } else if let turn {
            let translation = turn.isStreaming && turn.translatedText.isEmpty ? "翻译中…" : turn.translatedText
            let primary = (turn.side == side) ? turn.sourceText : translation
            transcriptLabel.text = primary
            transcriptLabel.textColor = .label
            let hasPrimary = !primary.isEmpty
            transcriptLabel.isHidden = !hasPrimary
            inputDivider.isHidden = !hasPrimary
            speakButton.isHidden = !hasPrimary
            speakButton.configuration?.image = UIImage(systemName: isSpeaking ? "waveform" : "speaker.wave.2")
            speakButton.configuration?.baseForegroundColor = isSpeaking ? TersoTheme.uiConversationTeal : .secondaryLabel
        } else {
            transcriptLabel.isHidden = true
            inputDivider.isHidden = true
            speakButton.isHidden = true
        }
    }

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

    func textViewDidBeginEditing(_ textView: UITextView) { onEditingChanged?(true) }
    func textViewDidEndEditing(_ textView: UITextView) { onEditingChanged?(false) }
}
