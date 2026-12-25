import SwiftUI

struct ConversationScreen: View {
    @Bindable var state: AppState
    @State private var facing = false
    @State private var clear = false
    @State private var top = ""
    @State private var bottom = ""
    @State private var focus: ConversationTurn.SpeakerSide?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    typealias Side = ConversationTurn.SpeakerSide

    var body: some View {
        VStack(spacing: 0) {
            if let banner = state.conversationFallbackBanner {
                Text(banner).font(.footnote).foregroundStyle(.secondary).padding(8)
            }
            if facing {
                if focus != .bottom {
                    half(.top).rotationEffect(.degrees(state.isTopFlipped && focus == nil ? 180 : 0))
                }
                Divider()
                if focus != .top { half(.bottom) }
            } else {
                transcript
                VStack(spacing: 8) {
                    composer(.top)
                    composer(.bottom)
                }.padding().background(.bar)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(facing ? "面对面" : "对话")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(facing ? .hidden : .visible, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(facing ? "并排对话" : "面对面", systemImage: facing ? "bubble.left.and.bubble.right" : "person.2") {
                    focus = nil
                    facing.toggle()
                }.labelStyle(.titleAndIcon)
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if focus != nil {
                    Button("完成", systemImage: "keyboard.chevron.compact.down") { focus = nil }
                }
                Menu("更多", systemImage: "ellipsis") {
                    Toggle("自动朗读", isOn: $state.autoSpeakConversation)
                    if facing { Toggle("翻转上半屏", isOn: $state.isTopFlipped) }
                    SettingsButton(state: state)
                    Button("清空对话", systemImage: "trash", role: .destructive) { clear = true }
                        .disabled(state.conversationTurns.isEmpty)
                }
            }
        }
        .confirmationDialog("清空本次对话？", isPresented: $clear, titleVisibility: .visible) {
            Button("清空对话", role: .destructive) { state.clearConversation() }
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 14) {
                    ForEach(state.conversationTurns) { turn in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(turn.sourceText).foregroundStyle(.secondary)
                            if turn.isStreaming && turn.translatedText.isEmpty { ProgressView() }
                            else { Text(turn.translatedText).font(.title3.weight(.medium)) }
                            if !turn.translatedText.isEmpty { play(turn, original: false) }
                        }
                        .textSelection(.enabled).padding()
                        .background(turn.side == .top ? Color(uiColor: .secondarySystemGroupedBackground) : TersoTheme.accent.opacity(0.12),
                                    in: RoundedRectangle(cornerRadius: 20))
                        .frame(maxWidth: .infinity, alignment: turn.side == .top ? .leading : .trailing)
                        .id(turn.id)
                    }
                }.padding()
            }
            .overlay {
                if state.conversationTurns.isEmpty {
                    ContentUnavailableView("开始对话", systemImage: "bubble.left.and.bubble.right",
                        description: Text("选择双方的语言，然后输入文字或点按麦克风。"))
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .onChange(of: state.conversationTurns.last?.id) {
                if let id = state.conversationTurns.last?.id {
                    withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
        }
    }

    private func half(_ side: Side) -> some View {
        VStack {
            ScrollView {
                if let turn = state.conversationTurns.last {
                    let original = turn.side == side
                    Text(original ? turn.sourceText : turn.translatedText).font(.title2).textSelection(.enabled)
                    if turn.isStreaming && !original { ProgressView() }
                    else { play(turn, original: original) }
                } else { Text("等待对话").foregroundStyle(.secondary) }
            }.defaultScrollAnchor(.center, for: .alignment)
            composer(side)
        }.padding().frame(maxHeight: .infinity)
    }

    private func play(_ turn: ConversationTurn, original: Bool) -> some View {
        let id = "\(turn.id)-\(original)"
        let playing = state.speechSynthesizer.speakingIdentifier == id
        return Button(playing ? "停止" : "朗读", systemImage: playing ? "stop.fill" : "speaker.wave.2") {
            state.speechSynthesizer.toggleSpeak(original ? turn.sourceText : turn.translatedText,
                language: .language(forCode: original ? turn.sourceLanguageCode : turn.targetLanguageCode), identifier: id)
        }.font(.subheadline)
    }

    private func composer(_ side: Side) -> some View {
        let language = side == .top ? state.topLanguage : state.bottomLanguage
        let draft = side == .top ? $top : $bottom
        let tag = side == .top ? "conv.top" : "conv.bottom"
        let recording = state.speechRecognizer.activeTag == tag && state.speechRecognizer.isRecording
        let send = !draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !recording
        return HStack {
            Menu {
                ForEach(TranslationLanguage.concreteLanguages) { choice in
                    Button {
                        if side == .top {
                            if choice == state.bottomLanguage { state.bottomLanguage = language }
                            state.topLanguage = choice
                        } else {
                            if choice == state.topLanguage { state.topLanguage = language }
                            state.bottomLanguage = choice
                        }
                    } label: {
                        if choice == language { Label(choice.displayName, systemImage: "checkmark") }
                        else { Text(choice.displayName) }
                    }
                }
            } label: { Text(language.shortName).font(.headline).frame(minHeight: 44) }
            .disabled(state.speechRecognizer.isRecording)
            ConversationEditor(text: draft, focus: $focus, side: side, language: language,
                               automatic: state.autoSwitchKeyboard) {
                state.submitConversationText(draft.wrappedValue, from: side)
                draft.wrappedValue = ""
            }
            .allowsHitTesting(!recording)
            Button {
                if send {
                    state.submitConversationText(draft.wrappedValue, from: side)
                    draft.wrappedValue = ""
                } else {
                    focus = nil
                    state.speechRecognizer.toggleRecording(locale: language.locale ?? .current, tag: tag,
                        onPartialResult: { draft.wrappedValue = $0 },
                        onFinalResult: { text in
                            draft.wrappedValue = ""
                            state.submitConversationText(text, from: side)
                        })
                }
            } label: {
                Image(systemName: send ? "arrow.up" : (recording ? "stop.fill" : "mic.fill"))
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.glassProminent).buttonBorderShape(.circle)
            .tint(recording ? .red : TersoTheme.accent)
            .disabled(state.speechRecognizer.isRecording && !recording)
            .accessibilityLabel(send ? "发送" : (recording ? "停止录音" : "语音输入"))
        }
        .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 6)
        .background(.background, in: RoundedRectangle(cornerRadius: 26))
    }
}
