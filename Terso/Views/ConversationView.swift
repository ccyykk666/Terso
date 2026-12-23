import SwiftUI
import UIKit

struct ConversationView: View {
    @Bindable var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showClearConfirm = false
    @State private var inputSide: ConversationTurn.SpeakerSide?
    @State private var draftInputText = ""
    @State private var isDraftFocused = true

    private var latestTopTurn: ConversationTurn? {
        appState.conversationTurns.last
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                headerBar

                if let banner = appState.conversationFallbackBanner {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle")
                            .font(.caption)
                        Text(banner)
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(TersoTheme.warning)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(TersoTheme.warning.opacity(0.12)))
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                // Top speaker card (flips 180° for face-to-face mode)
                conversationPane(
                    side: .top,
                    language: appState.topLanguage,
                    otherLanguage: appState.bottomLanguage,
                    isPrimaryMic: false,
                    onSelectLanguage: { appState.topLanguage = $0 }
                )
                .rotationEffect(.degrees(appState.isTopFlipped ? 180 : 0))
                .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.8), value: appState.isTopFlipped)

                // Bottom speaker card (my side)
                conversationPane(
                    side: .bottom,
                    language: appState.bottomLanguage,
                    otherLanguage: appState.topLanguage,
                    isPrimaryMic: true,
                    onSelectLanguage: { appState.bottomLanguage = $0 }
                )
            }
            .padding(.horizontal, TersoTheme.horizontalPadding)
            .padding(.top, 4)
            .padding(.bottom, 12)
            .background(TersoTheme.pageBackground.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .alert("清空当前对话？", isPresented: $showClearConfirm) {
                Button("清空", role: .destructive) {
                    appState.clearConversation()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("已保存的历史记录不受影响。")
            }
            .sheet(item: Binding(
                get: { inputSide.map(ConversationInputTarget.init) },
                set: { if $0 == nil { inputSide = nil } }
            )) { target in
                ConversationTextInputSheet(
                    language: target.side == .top ? appState.topLanguage : appState.bottomLanguage,
                    autoSwitchKeyboard: appState.autoSwitchKeyboard,
                    text: $draftInputText,
                    isFocused: $isDraftFocused
                ) { submitted in
                    appState.submitConversationText(submitted, from: target.side)
                    draftInputText = ""
                    inputSide = nil
                }
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Text("对话")
                .font(.title2.bold())
                .foregroundStyle(.primary)

            HStack(spacing: 5) {
                Circle()
                    .fill(appState.engineDotColor(for: appState.selectedEngine))
                    .frame(width: 6, height: 6)
                Text(appState.selectedEngine.displayName)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(TersoTheme.cardSurface))

            Spacer()

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                appState.isTopFlipped.toggle()
            } label: {
                Label("翻转上方", systemImage: "arrow.up.and.down.text.horizontal")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appState.isTopFlipped ? .white : .primary)
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(Capsule().fill(appState.isTopFlipped ? TersoTheme.cobalt : TersoTheme.cardSurface))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(appState.isTopFlipped ? "恢复方向" : "翻转上方")
            .accessibilityIdentifier("terso.flipTopButton")

            Button {
                appState.autoSpeakConversation.toggle()
            } label: {
                Image(systemName: appState.autoSpeakConversation ? "speaker.wave.2.fill" : "speaker.slash")
                    .font(.subheadline)
                    .foregroundStyle(appState.autoSpeakConversation ? .white : .secondary)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(appState.autoSpeakConversation ? TersoTheme.cobalt : TersoTheme.cardSurface))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("自动朗读")

            if !appState.conversationTurns.isEmpty {
                Button {
                    showClearConfirm = true
                } label: {
                    Image(systemName: "trash")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(TersoTheme.cardSurface))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空对话")
            }
        }
        .padding(.vertical, 4)
    }

    private func conversationPane(
        side: ConversationTurn.SpeakerSide,
        language: TranslationLanguage,
        otherLanguage: TranslationLanguage,
        isPrimaryMic: Bool,
        onSelectLanguage: @escaping (TranslationLanguage) -> Void
    ) -> some View {
        let isRecordingThisSide = appState.speechRecognizer.isRecording
            && appState.speechRecognizer.activeTag == (side == .top ? "conv.top" : "conv.bottom")

        // The text readable by the person on `side`:
        // If `turn.side == side`, they spoke `sourceText`; if `turn.side != side`, the other person's translation into `language` is `translatedText`.
        let displayedTurn = appState.conversationTurns.last

        return VStack(spacing: 12) {
            HStack {
                Menu {
                    ForEach(TranslationLanguage.concreteLanguages) { lang in
                        Button {
                            onSelectLanguage(lang)
                        } label: {
                            if lang == language {
                                Label(lang.displayName, systemImage: "checkmark")
                            } else {
                                Text(lang.displayName)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(language.displayName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(side == .top ? TersoTheme.cobalt : .primary)
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 36)
                }

                Spacer()

                if let turn = displayedTurn {
                    let textToSpeak = turn.side == side ? turn.sourceText : turn.translatedText
                    if !textToSpeak.isEmpty {
                        Button {
                            appState.speechSynthesizer.toggleSpeak(
                                textToSpeak,
                                language: language,
                                identifier: "conv.\(side)"
                            )
                        } label: {
                            Image(systemName: appState.speechSynthesizer.speakingIdentifier == "conv.\(side)" ? "waveform" : "speaker.wave.2")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(width: 36, height: 36)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("朗读")
                    }
                }
            }

            Spacer(minLength: 4)

            if isRecordingThisSide {
                VStack(spacing: 6) {
                    Text("正在聆听…")
                        .font(.headline)
                        .foregroundStyle(TersoTheme.danger)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else if let turn = displayedTurn {
                VStack(alignment: .leading, spacing: 6) {
                    if turn.side == side {
                        Text(turn.translatedText.isEmpty && turn.isStreaming ? "正在翻译…" : turn.translatedText)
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
                        Text(turn.translatedText.isEmpty && turn.isStreaming ? "正在翻译…" : turn.translatedText)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(side == .top ? TersoTheme.cobalt : .primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .textSelection(.enabled)
            } else {
                Text("轻点麦克风说话，或直接输入")
                    .font(.subheadline)
                    .foregroundStyle(Color(.tertiaryLabel))
                    .frame(maxWidth: .infinity, alignment: .center)
            }

            Spacer(minLength: 4)

            ZStack {
                Button {
                    let tag = side == .top ? "conv.top" : "conv.bottom"
                    let loc = language.locale ?? Locale(identifier: "zh-Hans")
                    appState.speechRecognizer.toggleRecording(locale: loc, tag: tag) { transcript in
                        if !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            appState.submitConversationText(transcript, from: side)
                        }
                    }
                } label: {
                    Image(systemName: isRecordingThisSide ? "stop.fill" : "mic.fill")
                        .font(.title3)
                        .foregroundStyle(isRecordingThisSide || isPrimaryMic ? .white : .primary)
                        .frame(width: 52, height: 52)
                        .background(
                            Circle().fill(
                                isRecordingThisSide
                                    ? TersoTheme.danger
                                    : (isPrimaryMic ? TersoTheme.cobalt : TersoTheme.nestedSurface)
                            )
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isRecordingThisSide ? "停止" : "说话")

                HStack {
                    Spacer()
                    Button {
                        draftInputText = ""
                        isDraftFocused = true
                        inputSide = side
                    } label: {
                        Image(systemName: "keyboard")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(TersoTheme.nestedSurface))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("输入")
                    .accessibilityIdentifier(side == .top ? "terso.convTopKeyboard" : "terso.convBottomKeyboard")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: TersoTheme.mainCardRadius, style: .continuous)
                .fill(TersoTheme.cardSurface)
        )
    }
}

private struct ConversationInputTarget: Identifiable {
    let side: ConversationTurn.SpeakerSide
    var id: String { side == .top ? "top" : "bottom" }
}

private struct ConversationTextInputSheet: View {
    let language: TranslationLanguage
    let autoSwitchKeyboard: Bool
    @Binding var text: String
    @Binding var isFocused: Bool
    let onSubmit: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text(language.displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if autoSwitchKeyboard {
                        Label(language.keyboardBadgeText, systemImage: "keyboard")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(TersoTheme.cobalt)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(TersoTheme.cobaltSoft))
                    }
                }

                LocalizedTextEditor(
                    text: $text,
                    isFocused: $isFocused,
                    locale: language.locale,
                    autoSwitchKeyboardEnabled: autoSwitchKeyboard,
                    placeholder: "输入或粘贴要翻译的文字",
                    fontSize: 20,
                    accessibilityIdentifier: "terso.conversationTextInput"
                )
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(TersoTheme.cardSurface)
                )

                Spacer()
            }
            .padding(16)
            .background(TersoTheme.pageBackground.ignoresSafeArea())
            .navigationTitle("输入对话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("翻译") {
                        onSubmit(text)
                        dismiss()
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }
}
