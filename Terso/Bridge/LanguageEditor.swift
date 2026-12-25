import SwiftUI

/// UITextView exposes keyboard locale preferences and marked text for CJK composition.
struct LanguageEditor: UIViewRepresentable {
    let textView: LocalizedTextView
    let state: AppState
    let source: Bool
    let next: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> LocalizedTextView {
        textView.delegate = context.coordinator
        textView.minHeight = 64
        textView.maxHeight = 220
        textView.textColor = source ? .label : TersoTheme.uiAccent
        textView.placeholderColor = .placeholderText
        textView.accessibilityIdentifier = source ? "terso.sourceTextInput" : "terso.targetTextInput"
        return textView
    }

    func updateUIView(_ view: LocalizedTextView, context: Context) {
        context.coordinator.editor = self
        let text = source ? state.sourceText : state.translatedText
        let placeholder = (source ? state.sourceLanguage : state.targetLanguage).inputPlaceholder
        if view.placeholderText != placeholder { view.placeholderText = placeholder }
        view.autoSwitchKeyboardEnabled = state.autoSwitchKeyboard
        view.locale = source ? state.effectiveKeyboardLocale : state.effectiveTargetKeyboardLocale
        let style: UIFont.TextStyle = text.count > 80 ? .body : .title2
        let font = UIFont.preferredFont(forTextStyle: style, compatibleWith: view.traitCollection)
        if view.font != font { view.font = font }
        if view.markedTextRange == nil, view.text != text {
            view.text = text
            view.updatePlaceholderVisibility()
            view.updateScrollAndHeight()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: LocalizedTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: min(uiView.maxHeight, max(uiView.minHeight, height)))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var editor: LanguageEditor
        init(_ editor: LanguageEditor) { self.editor = editor }

        func textViewDidBeginEditing(_ textView: UITextView) {
            editor.state.isSourceFocused = true
            editor.state.activeKeyboardPrimaryLanguage = textView.textInputMode?.primaryLanguage
        }
        func textViewDidEndEditing(_ textView: UITextView) {
            editor.state.isSourceFocused = false
        }
        func textViewDidChange(_ textView: UITextView) {
            editor.textView.updatePlaceholderVisibility()
            editor.textView.updateScrollAndHeight()
            guard textView.markedTextRange == nil else { return }
            if editor.source { editor.state.handleSourceTextChanged(textView.text) }
            else { editor.state.handleTargetTextChanged(textView.text) }
        }
        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard text == "\n", textView.markedTextRange == nil else { return true }
            let state = editor.state
            if textView.text.isEmpty { textView.resignFirstResponder() }
            else if !state.isTranslating && state.currentFailure == nil && !state.activeOutputText.isEmpty { editor.next() }
            else { state.triggerTranslation(immediate: true) }
            return false
        }
    }
}
