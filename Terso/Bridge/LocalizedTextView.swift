import UIKit

/// Native UIKit UITextView subclass that forces the iOS system keyboard to match a specific
/// Locale even when the user has not pre-installed that keyboard in iOS Settings,
/// matching Apple Translate's native keyboard-switching behavior.
final class LocalizedTextView: UITextView {
    var locale: Locale? {
        didSet {
            guard oldValue?.identifier != locale?.identifier else { return }
            applyKeyboardLocaleChange()
        }
    }

    var autoSwitchKeyboardEnabled: Bool = true {
        didSet {
            guard oldValue != autoSwitchKeyboardEnabled else { return }
            applyKeyboardLocaleChange()
        }
    }

    var placeholderText: String = "" {
        didSet {
            placeholderLabel.text = placeholderText
            accessibilityLabel = placeholderText
            updatePlaceholderVisibility()
        }
    }

    var placeholderColor: UIColor = .tertiaryLabel {
        didSet {
            placeholderLabel.textColor = placeholderColor
        }
    }

    var minHeight: CGFloat = 68
    var maxHeight: CGFloat = 220

    var onActiveKeyboardModeChange: ((String?) -> Void)?

    private let placeholderLabel: UILabel = {
        let label = UILabel()
        label.numberOfLines = 0
        label.textColor = .tertiaryLabel
        label.translatesAutoresizingMaskIntoConstraints = false
        label.isUserInteractionEnabled = false
        return label
    }()

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        setupAppearance()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupAppearance()
    }

    private func setupAppearance() {
        backgroundColor = .clear
        textColor = .label
        tintColor = TersoTheme.uiCobalt
        textContainerInset = UIEdgeInsets(top: 2, left: 0, bottom: 2, right: 0)
        textContainer.lineFragmentPadding = 0
        adjustsFontForContentSizeCategory = true
        isScrollEnabled = false
        returnKeyType = .default

        addSubview(placeholderLabel)
        NSLayoutConstraint.activate([
            placeholderLabel.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            placeholderLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            placeholderLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        placeholderLabel.font = font
        updatePlaceholderVisibility()
    }

    override var font: UIFont? {
        didSet {
            placeholderLabel.font = font
            invalidateIntrinsicContentSize()
        }
    }

    override var text: String! {
        didSet {
            updatePlaceholderVisibility()
            updateScrollAndHeight()
        }
    }

    func updatePlaceholderVisibility() {
        placeholderLabel.isHidden = !(text ?? "").isEmpty
    }

    func updateScrollAndHeight() {
        let targetWidth = bounds.width > 0 ? bounds.width : 300
        let fitted = sizeThatFits(CGSize(width: targetWidth, height: .greatestFiniteMagnitude))
        let needsScroll = fitted.height > maxHeight
        if isScrollEnabled != needsScroll {
            isScrollEnabled = needsScroll
        }
        invalidateIntrinsicContentSize()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let targetWidth = bounds.width
        if targetWidth > 0 {
            let fitted = sizeThatFits(CGSize(width: targetWidth, height: .greatestFiniteMagnitude))
            let needsScroll = fitted.height > maxHeight
            if isScrollEnabled != needsScroll {
                isScrollEnabled = needsScroll
            }
        }
    }

    private func applyKeyboardLocaleChange() {
        if let locale, Locale.Language(identifier: locale.identifier).characterDirection == .rightToLeft {
            semanticContentAttribute = .forceRightToLeft
            textAlignment = .right
            placeholderLabel.textAlignment = .right
        } else {
            semanticContentAttribute = .unspecified
            textAlignment = .natural
            placeholderLabel.textAlignment = .natural
        }
        reloadInputViews()
        onActiveKeyboardModeChange?(textInputMode?.primaryLanguage)
    }

    override var textInputMode: UITextInputMode? {
        guard autoSwitchKeyboardEnabled, let locale else {
            return super.textInputMode
        }

        let controllerSelector = NSSelectorFromString("sharedInputModeController")
        let suggestedSelector = NSSelectorFromString("suggestedInputModesForLocales:")
        guard UIKeyboardInputModeController.responds(to: controllerSelector) else {
            return super.textInputMode
        }
        let controller = UIKeyboardInputModeController.shared
        guard controller.responds(to: suggestedSelector) else {
            return super.textInputMode
        }
        let inputModes = controller.suggestedInputModes(for: [locale])
        return inputModes.first ?? super.textInputMode
    }

    override var _additionalTextInputLocales: [Locale]? {
        guard autoSwitchKeyboardEnabled, let locale else {
            return super._additionalTextInputLocales
        }
        return [locale]
    }

    override var intrinsicContentSize: CGSize {
        let targetWidth = bounds.width > 0 ? bounds.width : 300
        let fitted = sizeThatFits(CGSize(width: targetWidth, height: .greatestFiniteMagnitude))
        let clamped = min(max(minHeight, fitted.height), maxHeight)
        return CGSize(width: UIView.noIntrinsicMetric, height: clamped)
    }
}
