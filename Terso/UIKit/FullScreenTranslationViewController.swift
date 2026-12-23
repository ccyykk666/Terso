import UIKit

/// Pure UIKit full-screen display controller for showing translations clearly across a table.
/// Follows `copy-v2.md`: no bottom hint sentence, only language badge, large text, pronunciation, and actions.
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
        pairLabel.font = .preferredFont(forTextStyle: .subheadline).withWeight(.semibold)
        pairLabel.textColor = .secondaryLabel
        pairLabel.translatesAutoresizingMaskIntoConstraints = false

        let pairContainer = UIView()
        pairContainer.backgroundColor = TersoTheme.uiNestedSurface
        pairContainer.layer.cornerRadius = 15
        pairContainer.layer.cornerCurve = .continuous
        pairContainer.translatesAutoresizingMaskIntoConstraints = false
        pairContainer.addSubview(pairLabel)
        NSLayoutConstraint.activate([
            pairLabel.topAnchor.constraint(equalTo: pairContainer.topAnchor, constant: 6),
            pairLabel.bottomAnchor.constraint(equalTo: pairContainer.bottomAnchor, constant: -6),
            pairLabel.leadingAnchor.constraint(equalTo: pairContainer.leadingAnchor, constant: 12),
            pairLabel.trailingAnchor.constraint(equalTo: pairContainer.trailingAnchor, constant: -12),
        ])

        var closeConfig = UIButton.Configuration.filled()
        closeConfig.image = UIImage(
            systemName: "xmark",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        )
        closeConfig.baseBackgroundColor = TersoTheme.uiNestedSurface
        closeConfig.baseForegroundColor = .label
        closeConfig.cornerStyle = .capsule
        let closeButton = UIButton(configuration: closeConfig)
        closeButton.accessibilityLabel = "关闭"
        closeButton.accessibilityIdentifier = "terso.closeFullScreenButton"
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)

        let textLabel = UILabel()
        textLabel.text = translatedText
        textLabel.font = .systemFont(ofSize: 40, weight: .bold)
        textLabel.textColor = TersoTheme.uiCobalt
        textLabel.numberOfLines = 0
        textLabel.textAlignment = .center
        textLabel.adjustsFontSizeToFitWidth = true
        textLabel.minimumScaleFactor = 0.45
        textLabel.translatesAutoresizingMaskIntoConstraints = false

        let centerStack = UIStackView(arrangedSubviews: [textLabel])
        centerStack.axis = .vertical
        centerStack.spacing = 14
        centerStack.alignment = .center
        centerStack.translatesAutoresizingMaskIntoConstraints = false

        if let pronunciation, !pronunciation.isEmpty {
            let pronLabel = UILabel()
            pronLabel.text = pronunciation
            pronLabel.font = .preferredFont(forTextStyle: .title3)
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

        view.addSubview(pairContainer)
        view.addSubview(closeButton)
        view.addSubview(centerStack)
        view.addSubview(actionStack)

        NSLayoutConstraint.activate([
            pairContainer.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            pairContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),

            closeButton.centerYAnchor.constraint(equalTo: pairContainer.centerYAnchor),
            closeButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            closeButton.widthAnchor.constraint(equalToConstant: 40),
            closeButton.heightAnchor.constraint(equalToConstant: 40),

            centerStack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            centerStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            centerStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            centerStack.topAnchor.constraint(greaterThanOrEqualTo: pairContainer.bottomAnchor, constant: 24),
            centerStack.bottomAnchor.constraint(lessThanOrEqualTo: actionStack.topAnchor, constant: -24),

            actionStack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            actionStack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -28),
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
        var config = UIButton.Configuration.filled()
        config.title = isSpeaking ? "停止" : "朗读"
        config.image = UIImage(systemName: isSpeaking ? "waveform" : "speaker.wave.2.fill")
        config.imagePadding = 6
        config.baseBackgroundColor = TersoTheme.uiCobalt
        config.baseForegroundColor = .white
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 11, leading: 20, bottom: 11, trailing: 20)
        speakButton.configuration = config
    }

    private func configureCopyButton(copied: Bool) {
        var config = UIButton.Configuration.filled()
        config.title = copied ? "已复制" : "复制"
        config.image = UIImage(systemName: copied ? "checkmark" : "doc.on.doc")
        config.imagePadding = 6
        config.baseBackgroundColor = TersoTheme.uiNestedSurface
        config.baseForegroundColor = .label
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 11, leading: 20, bottom: 11, trailing: 20)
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
