import UIKit

/// Pure UIKit full-screen display controller for showing translations clearly across a table.
final class FullScreenTranslationViewController: UIViewController {
    private let sourceLanguage: TranslationLanguage
    private let targetLanguage: TranslationLanguage
    private let translatedText: String
    private let pronunciation: String?
    private let speechSynthesizer: SpeechSynthesizerManager
    private let onCopy: () -> Void
    private let observer = StateObserver()

    private let speakButton = UIButton(type: .system)
    private let copyButton = UIButton(type: .system)
    private var resetCopyTask: Task<Void, Never>?

    init(
        sourceLanguage: TranslationLanguage,
        targetLanguage: TranslationLanguage,
        translatedText: String,
        pronunciation: String?,
        speechSynthesizer: SpeechSynthesizerManager,
        onCopy: @escaping () -> Void
    ) {
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.translatedText = translatedText
        self.pronunciation = pronunciation
        self.speechSynthesizer = speechSynthesizer
        self.onCopy = onCopy
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        buildLayout()
        observeSpeechState()
    }

    private func buildLayout() {
        let pairLabel = UILabel()
        pairLabel.text = "\(sourceLanguage.shortName) → \(targetLanguage.shortName)"
        pairLabel.font = .preferredFont(forTextStyle: .subheadline)
        pairLabel.adjustsFontForContentSizeCategory = true
        pairLabel.textColor = .secondaryLabel

        var closeConfig = UIButton.Configuration.glass()
        closeConfig.cornerStyle = .capsule
        closeConfig.image = UIImage(systemName: "xmark")
        let closeButton = UIButton(configuration: closeConfig)
        closeButton.setContentHuggingPriority(.required, for: .horizontal)
        closeButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        closeButton.accessibilityLabel = "关闭"
        closeButton.accessibilityIdentifier = "terso.closeFullScreenButton"
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)

        let header = UIStackView(arrangedSubviews: [pairLabel, closeButton])
        header.alignment = .center
        header.translatesAutoresizingMaskIntoConstraints = false

        let textLabel = UILabel()
        textLabel.text = translatedText
        textLabel.font = .preferredFont(forTextStyle: .largeTitle)
        textLabel.adjustsFontForContentSizeCategory = true
        textLabel.numberOfLines = 0
        textLabel.textAlignment = .center

        let centerStack = UIStackView(arrangedSubviews: [textLabel])
        centerStack.axis = .vertical
        centerStack.spacing = 14
        centerStack.translatesAutoresizingMaskIntoConstraints = false

        if let pronunciation, !pronunciation.isEmpty {
            let pronLabel = UILabel()
            pronLabel.text = pronunciation
            pronLabel.font = .preferredFont(forTextStyle: .title3)
            pronLabel.adjustsFontForContentSizeCategory = true
            pronLabel.textColor = .secondaryLabel
            pronLabel.numberOfLines = 0
            pronLabel.textAlignment = .center
            centerStack.addArrangedSubview(pronLabel)
        }

        configureSpeakButton(isSpeaking: false)
        speakButton.addTarget(self, action: #selector(speakTapped), for: .touchUpInside)

        configureCopyButton(copied: false)
        copyButton.addTarget(self, action: #selector(copyTapped), for: .touchUpInside)

        let actionStack = UIStackView(arrangedSubviews: [speakButton, copyButton])
        actionStack.axis = .horizontal
        actionStack.spacing = 12
        actionStack.translatesAutoresizingMaskIntoConstraints = false

        let scrollView = UIScrollView()
        scrollView.topEdgeEffect.style = .soft
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(centerStack)
        view.addSubview(header)
        view.addSubview(scrollView)
        view.addSubview(actionStack)

        // Center short translations while letting longer passages scroll above the actions.
        let content = scrollView.contentLayoutGuide
        let frame = scrollView.frameLayoutGuide
        let fitHeight = content.heightAnchor.constraint(equalTo: frame.heightAnchor)
        fitHeight.priority = .defaultLow
        let margins = view.layoutMarginsGuide
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            header.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            header.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),

            scrollView.topAnchor.constraint(equalTo: header.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: actionStack.topAnchor),
            content.widthAnchor.constraint(equalTo: frame.widthAnchor),
            content.heightAnchor.constraint(greaterThanOrEqualTo: frame.heightAnchor),
            fitHeight,
            centerStack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            centerStack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            centerStack.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            centerStack.topAnchor.constraint(greaterThanOrEqualTo: content.topAnchor, constant: 16),
            centerStack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -16),

            actionStack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            actionStack.leadingAnchor.constraint(greaterThanOrEqualTo: margins.leadingAnchor),
            actionStack.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            actionStack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
        ])
    }

    private func observeSpeechState() {
        observer.start { [weak self] in
            guard let self else { return }
            let isSpeaking = self.speechSynthesizer.speakingIdentifier == "fullscreen"
            self.configureSpeakButton(isSpeaking: isSpeaking)
        }
    }

    private func configureSpeakButton(isSpeaking: Bool) {
        var config = isSpeaking ? UIButton.Configuration.prominentGlass() : UIButton.Configuration.glass()
        config.cornerStyle = .capsule
        config.title = isSpeaking ? "停止" : "朗读"
        config.image = UIImage(systemName: isSpeaking ? "waveform" : "speaker.wave.2.fill")
        config.imagePadding = 6
        config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 18, bottom: 10, trailing: 18)
        speakButton.configuration = config
    }

    private func configureCopyButton(copied: Bool) {
        var config = copied ? UIButton.Configuration.prominentGlass() : UIButton.Configuration.glass()
        config.cornerStyle = .capsule
        config.title = copied ? "已复制" : "复制"
        config.image = UIImage(systemName: copied ? "checkmark" : "doc.on.doc")
        config.imagePadding = 6
        config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 18, bottom: 10, trailing: 18)
        copyButton.configuration = config
    }

    @objc private func closeTapped() {
        speechSynthesizer.stop()
        dismiss(animated: true)
    }

    @objc private func speakTapped() {
        speechSynthesizer.toggleSpeak(translatedText, language: targetLanguage, identifier: "fullscreen")
    }

    @objc private func copyTapped() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onCopy()
        configureCopyButton(copied: true)
        resetCopyTask?.cancel()
        resetCopyTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled {
                self?.configureCopyButton(copied: false)
            }
        }
    }
}

extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        let descriptor = fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: weight],
        ])
        return UIFont(descriptor: descriptor, size: pointSize)
    }
}
