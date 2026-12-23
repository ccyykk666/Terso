import SwiftUI
import UIKit

/// UITextView subclass that forces the iOS system keyboard to match a specific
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
            updatePlaceholderVisibility()
        }
    }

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
        }
    }

    override var text: String! {
        didSet {
            updatePlaceholderVisibility()
        }
    }

    func updatePlaceholderVisibility() {
        placeholderLabel.isHidden = !(text ?? "").isEmpty
    }

    private func applyKeyboardLocaleChange() {
        // Update semantic direction for RTL languages such as Arabic.
        if let locale, Locale.Language(identifier: locale.identifier).characterDirection == .rightToLeft {
            semanticContentAttribute = .forceRightToLeft
            textAlignment = .right
        } else {
            semanticContentAttribute = .unspecified
            textAlignment = .natural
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
        let targetWidth = bounds.width > 0 ? bounds.width : UIScreen.main.bounds.width - 64
        let size = sizeThatFits(CGSize(width: targetWidth, height: .greatestFiniteMagnitude))
        return CGSize(width: UIView.noIntrinsicMetric, height: max(76, size.height))
    }
}

/// SwiftUI wrapper around `LocalizedTextView` with dynamic height, automatic keyboard switching,
/// focus synchronization, and a native Done accessory button.
struct LocalizedTextEditor: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    var locale: Locale?
    var autoSwitchKeyboardEnabled: Bool
    var placeholder: String
    var fontSize: CGFloat = 22
    var accessibilityIdentifier: String = "terso.sourceTextInput"
    var onActiveKeyboardModeChange: ((String?) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> LocalizedTextView {
        let textView = LocalizedTextView()
        textView.delegate = context.coordinator
        textView.font = UIFont.systemFont(ofSize: fontSize, weight: .medium)
        textView.textColor = .label
        textView.tintColor = UIColor(TersoTheme.cobalt)
        textView.placeholderText = placeholder
        textView.locale = locale
        textView.autoSwitchKeyboardEnabled = autoSwitchKeyboardEnabled
        textView.accessibilityIdentifier = accessibilityIdentifier
        textView.accessibilityLabel = placeholder
        textView.onActiveKeyboardModeChange = onActiveKeyboardModeChange
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let toolbar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        toolbar.sizeToFit()
        let spacer = UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil)
        let done = UIBarButtonItem(
            title: "完成",
            style: .done,
            target: context.coordinator,
            action: #selector(Coordinator.dismissKeyboard)
        )
        toolbar.items = [spacer, done]
        textView.inputAccessoryView = toolbar

        context.coordinator.textView = textView
        return textView
    }

    func updateUIView(_ uiView: LocalizedTextView, context: Context) {
        context.coordinator.parent = self
        if uiView.text != text {
            uiView.text = text
            uiView.invalidateIntrinsicContentSize()
        }
        let targetFont = UIFont.systemFont(ofSize: fontSize, weight: .medium)
        if uiView.font?.pointSize != targetFont.pointSize {
            uiView.font = targetFont
            uiView.invalidateIntrinsicContentSize()
        }
        uiView.placeholderText = placeholder
        uiView.autoSwitchKeyboardEnabled = autoSwitchKeyboardEnabled
        uiView.locale = locale
        uiView.onActiveKeyboardModeChange = onActiveKeyboardModeChange
        uiView.updatePlaceholderVisibility()

        if isFocused, !uiView.isFirstResponder {
            DispatchQueue.main.async {
                uiView.becomeFirstResponder()
            }
        } else if !isFocused, uiView.isFirstResponder {
            DispatchQueue.main.async {
                uiView.resignFirstResponder()
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: LocalizedTextView, context: Context) -> CGSize? {
        let width = proposal.width ?? max(240, UIScreen.main.bounds.width - 64)
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: min(max(76, fitted.height), 240))
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: LocalizedTextEditor
        weak var textView: LocalizedTextView?

        init(parent: LocalizedTextEditor) {
            self.parent = parent
        }

        func textViewDidChange(_ textView: UITextView) {
            let newValue = textView.text ?? ""
            if parent.text != newValue {
                parent.text = newValue
            }
            if let localized = textView as? LocalizedTextView {
                localized.updatePlaceholderVisibility()
                localized.invalidateIntrinsicContentSize()
            }
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            if !parent.isFocused {
                parent.isFocused = true
            }
            if let localized = textView as? LocalizedTextView {
                localized.onActiveKeyboardModeChange?(localized.textInputMode?.primaryLanguage)
            }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if parent.isFocused {
                parent.isFocused = false
            }
        }

        @objc func dismissKeyboard() {
            textView?.resignFirstResponder()
        }
    }
}
